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
        if method == "getSettings" {
            return ["values": store.appSettingValues(miniApp).mapValues(\.json)]
        }
        if method == "setSetting" {
            guard let id = params["id"] as? String, let value = params["value"].flatMap(AppSettingValue.init(json:)),
                  store.setAppSetting(miniApp, id: id, value: value) else {
                throw BridgeError(code: "invalid_parameters", message: "Unknown setting or a value of the wrong type; declare it in the manifest's settings")
            }
            return ["ok": true]
        }
        if method == "generateImage" {
            guard miniApp.runtimeWebManifest?.permissions.contains(.imageGeneration) == true else {
                throw BridgeError(code: "permission_denied", message: "Declare the imageGeneration permission in the manifest to generate images")
            }
            do { return try await ImageGenerationService.generate(params: params, app: miniApp, settings: store.settings) }
            catch { throw BridgeError(code: "generation_failed", message: error.localizedDescription) }
        }
        if method == "getUsageLimits" {
            guard miniApp.runtimeWebManifest?.permissions.contains(.agentSessionsRead) == true else {
                throw BridgeError(code: "permission_denied", message: "Declare the agentSessionsRead permission in the manifest to read plan limits")
            }
            return await usageLimits(refresh: params["refresh"] as? Bool ?? false)
        }
        if method == "connectorStatus" || method == "connectorRequest" {
            let connectors = ConnectorService.shared
            do {
                return method == "connectorStatus"
                    ? try connectors.status(app: miniApp, params: params)
                    : try await connectors.request(app: miniApp, params: params)
            } catch let error as ConnectorService.ConnectorError {
                throw BridgeError(code: error.code, message: error.message)
            }
        }
        if method == "openSelf" {
            IslandService.shared.openApp(miniApp.id, store: store)
            return ["ok": true]
        }
        if surfaceMethods.contains(method) {
            return try surfaceCall(method: method, params: params, miniApp: miniApp)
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

    static let surfaceMethods: Set<String> = ["getSurfaces", "surfaceUpdate", "surfaceEnd", "surfaceResize", "surfacePost", "surfaceTracked"]

    /// `orc.surfaces` and `orc.surface(zone)`: zones of the app on this Mac besides its main page. Using a zone needs
    /// the app to declare it in the manifest's `surfaces`.
    private static func surfaceCall(method: String, params: [String: Any], miniApp: MiniAppDefinition) throws -> Any {
        guard let manifest = miniApp.runtimeWebManifest else { throw BridgeError(code: "app_unavailable", message: "App unavailable") }
        switch method {
        case "getSurfaces":
            return ["device": DeliveryTarget.mac.rawValue, "surfaces": manifest.surfaceList(on: .mac)]
        case "surfaceTracked":
            // Added with + in the island: the app should keep its status up all the time.
            return ["tracked": (AppStore.shared.settings.islandTrackedApps ?? []).contains(miniApp.id.uuidString)]
        case "surfacePost":
            let from = SurfaceZone(rawValue: params["from"] as? String ?? "") ?? .main
            let to = (params["zone"] as? String).flatMap(SurfaceZone.init(rawValue:))
            if miniApp.runtimeID == "token-usage", from == .island,
               manifest.permissions.contains(.agentSessionsRead),
               let data = params["data"] as? [String: Any], data["type"] as? String == "agent-token-usage",
               let sessions = data["sessions"] as? [[String: Any]] {
                let island = IslandService.shared
                let store = AppStore.shared
                if island.isOpen, !island.showingSettings, island.displayedPage(in: store).appID == miniApp.id {
                    island.recordSessionTokenCounts(sessions)
                }
                return ["ok": true]
            }
            SurfacePages.emit(appID: miniApp.id, zone: to, exceptZone: to == nil ? from : nil, type: "message",
                              data: ["zone": from.rawValue, "data": params["data"] ?? NSNull()])
            return ["ok": true]
        default:
            break
        }
        guard let zone = SurfaceZone(rawValue: params["zone"] as? String ?? ""), zone != .main else {
            throw BridgeError(code: "invalid_parameters", message: "Unknown surface zone")
        }
        guard manifest.surface(zone) != nil else {
            throw BridgeError(code: "permission_denied",
                              message: "\(miniApp.name) does not declare the \(zone.rawValue) surface; add {\"zone\": \"\(zone.rawValue)\"} to surfaces in its manifest")
        }
        guard zone.support(on: .mac) == .supported else {
            throw BridgeError(code: "unavailable_on_target", message: "The \(zone.rawValue) surface is not available on the Mac yet")
        }
        let island = IslandService.shared
        switch method {
        case "surfaceUpdate": island.update(miniApp, key: IslandContent.key(from: params), content: try IslandContent(params: params))
        // Without an id, end() ends every activity of the app, as it did when an app had only one.
        case "surfaceEnd": island.end(appID: miniApp.id, key: params["id"] == nil ? nil : IslandContent.key(from: params))
        default:
            guard let height = params["height"] as? NSNumber else { throw BridgeError(code: "invalid_parameters", message: "Missing height") }
            island.resize(miniApp, height: CGFloat(height.doubleValue))
        }
        return ["ok": true]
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

    /// Plan limits Orc already tracks for the chat engines (`UsageLimits`): Claude from `claude -p /usage` and its replies,
    /// Codex from its session files, Antigravity from `agy -p /usage`. `refresh` asks Claude and Codex again (throttled).
    static func usageLimits(refresh: Bool) async -> [String: Any] {
        let limits = UsageLimits.shared
        if refresh {
            await limits.refreshCodex()
            await limits.refreshClaude()
        }
        var engines: [String: Any] = [:]
        for engine in WorkerKind.allCases {
            guard let snapshot = limits.snapshot(for: engine) else { continue }
            engines[engine.rawValue] = [
                "updatedAt": snapshot.updatedAt.timeIntervalSince1970 * 1000,
                "windows": snapshot.windows.map {
                    ["label": $0.label, "percent": $0.percent, "resetsAt": $0.resetsAt.timeIntervalSince1970 * 1000] as [String: Any]
                },
            ] as [String: Any]
        }
        return ["engines": engines]
    }
}
