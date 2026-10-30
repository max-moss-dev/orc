import AppKit
import Foundation

/// Runs one `window.orc` bridge call for a web mini app. Shared by the Mac webview
/// and by devices that relay calls over the delivery protocol.
@MainActor
enum RuntimeBridgeDispatcher {
    struct BridgeError: LocalizedError {
        let code: String
        let message: String
        var errorDescription: String? { message }
    }

    /// Methods a remote device may relay to the Mac. Everything else is either done on the
    /// device itself (clipboard, openURL) or not offered there (terminal, process control).
    static let relayableMethods: Set<String> = [
        "getCapabilities", "getCPUUsage", "getMemoryUsage", "getStorageUsage", "scanStorageFolders",
        "getActiveApps", "getAppIcon", "getLargeContainerUsage", "getContainerUsage", "getContainerDiskUsage",
        "performContainerAction", "getAppState", "setAppState", "createTask", "listTasks", "getTask",
        "appendTask", "reloadApps", "getBackendStatus", "getBackendLogs", "restartBackend",
    ]

    static func call(method: String, params: [String: Any], miniApp: MiniAppDefinition, store: AppStore) async throws -> Any {
        if let manifest = miniApp.runtimeWebManifest, method.hasSuffix("Backend") || method.hasPrefix("getBackend") || method == "backendRequest" {
            let backends = MiniAppBackendService.shared
            let dataDirectory = store.backendDataDirectory(for: miniApp)
            switch method {
            case "backendRequest":
                return try await backends.request(miniApp, dataDirectory: dataDirectory, params: params)
            case "getBackendStatus":
                return backends.status(runtimeID: miniApp.runtimeID, manifest: manifest)
            case "getBackendLogs":
                return ["lines": backends.recentLogs(runtimeID: miniApp.runtimeID)]
            case "restartBackend":
                if let runtimeID = miniApp.runtimeID { backends.stop(runtimeID: runtimeID) }
                let port = try await backends.ensureRunning(miniApp, dataDirectory: dataDirectory)
                return ["ok": true, "port": port]
            default:
                throw BridgeError(code: "unknown_method", message: "Unknown backend method")
            }
        }
        if method.hasPrefix("web"), ["webOpen", "webEval", "webShow", "webHide", "webStatus", "webClose"].contains(method) {
            let web = WebSurfaceService.shared
            switch method {
            case "webOpen": return try web.open(app: miniApp, params: params)
            case "webEval": return try await web.evaluate(app: miniApp, params: params)
            case "webShow": return try web.setVisible(true, app: miniApp, params: params)
            case "webHide": return try web.setVisible(false, app: miniApp, params: params)
            case "webStatus": return try web.status(app: miniApp, params: params)
            default: return try web.close(app: miniApp, params: params)
            }
        }
        if method == "performActiveAppAction", ["quit", "pause"].contains(params["action"] as? String ?? "") {
            guard miniApp.runtimeWebManifest?.permissions.contains(.activeAppsControl) == true,
                  let pid = params["pid"] as? Int,
                  let app = store.activeApps.first(where: { Int($0.processID) == pid }),
                  app.processID != ProcessInfo.processInfo.processIdentifier else {
                throw BridgeError(code: "permission_denied", message: "Choose an available app with process control permission")
            }
            let alert = NSAlert()
            alert.messageText = (params["action"] as? String == "quit" ? "Quit " : "Pause ") + app.name + "?"
            alert.informativeText = "This affects the app and its helper processes. Unsaved work or running services may be interrupted."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Continue")
            guard alert.runModal() == .alertSecondButtonReturn else {
                return ["ok": false, "cancelled": true]
            }
        }
        var result = try store.performRuntimeWebBridgeCall(method: method, params: params, miniApp: miniApp)
        if method == "getLargeContainerUsage" {
            result = try await ContainerToolsService.shared.largeUsage()
        }
        if method == "getContainerDiskUsage" {
            result = try await ContainerToolsService.shared.diskUsage()
        }
        if method == "getContainerUsage" {
            result = await ContainerToolsService.shared.snapshot()
        }
        if method == "performContainerAction" {
            let plan = try ContainerToolsService.plan(action: params["action"] as? String ?? "", target: params["target"] as? String ?? "")
            let alert = NSAlert()
            alert.messageText = plan.title
            alert.informativeText = plan.impact + "\n\nCommand: " + plan.command
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Continue")
            guard alert.runModal() == .alertSecondButtonReturn else {
                return ["ok": false, "cancelled": true]
            }
            result = try await ContainerToolsService.shared.execute(plan)
        }
        if method == "scanStorageFolders" {
            let scan = try await StorageSnapshotService.scanHome()
            result["folders"] = scan.folders.map { ["name": $0.name, "bytes": $0.bytes] as [String: Any] }
            result["incomplete"] = scan.incomplete
        }
        return result
    }

    /// A call relayed from a paired device. Adds the target checks on top of the app's own permissions.
    static func relayedCall(method: String, params: [String: Any], miniApp: MiniAppDefinition,
                            target: DeliveryTarget, store: AppStore) async throws -> Any {
        guard let manifest = miniApp.runtimeWebManifest, manifest.targets.contains(target) else {
            throw BridgeError(code: "permission_denied", message: "\(miniApp.name) is not enabled for \(target.rawValue) devices")
        }
        guard relayableMethods.contains(method) else {
            throw BridgeError(code: "unavailable_on_target", message: "\(method) is not available on \(target.rawValue) devices")
        }
        let result = try await call(method: method, params: params, miniApp: miniApp, store: store)
        guard method == "getCapabilities", var capabilities = result as? [String: Any] else { return result }
        capabilities["target"] = target.rawValue
        capabilities["availability"] = Dictionary(uniqueKeysWithValues: manifest.permissions.map {
            ($0.rawValue, target.availability(of: $0).rawValue)
        })
        return capabilities
    }
}
