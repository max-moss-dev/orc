import AVFoundation
import SwiftUI
import WebKit

struct RuntimeWebAppHostView: View {
    @ObservedObject var store: AppStore
    var miniApp: MiniAppDefinition

    private var folderURL: URL? {
        guard let path = miniApp.runtimeFolderPath, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private var entryURL: URL? {
        guard let folderURL,
              let entry = miniApp.runtimeWebManifest?.entry,
              !entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return folderURL?.appendingPathComponent("index.html")
        }
        return folderURL.appendingPathComponent(entry)
    }

    var body: some View {
        if let folderURL, let entryURL {
            RuntimeWebView(
                store: store,
                miniApp: miniApp,
                folderURL: folderURL,
                entryURL: entryURL,
                reloadToken: miniApp.runtimeVersionToken ?? ""
            )
        } else {
            ContentUnavailableView(
                "Web App Unavailable",
                systemImage: "exclamationmark.triangle",
                description: Text("This runtime web app folder or entry file is missing.")
            )
        }
    }
}

private struct RuntimeWebView: NSViewRepresentable {
    @ObservedObject var store: AppStore
    var miniApp: MiniAppDefinition
    var folderURL: URL
    var entryURL: URL
    var reloadToken: String

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        configuration.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "orcBridge")
        configuration.userContentController.addUserScript(WKUserScript(
            source: injectedBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.uiDelegate = context.coordinator
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = true
        load(entryURL: entryURL, folderURL: folderURL, into: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.store = store
        coordinator.miniApp = miniApp
        let signature = entryURL.path + "::" + reloadToken
        guard coordinator.lastSignature != signature else { return }
        coordinator.lastSignature = signature
        load(entryURL: entryURL, folderURL: folderURL, into: webView)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "orcBridge", contentWorld: .page)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, miniApp: miniApp)
    }

    private func load(entryURL: URL, folderURL: URL, into webView: WKWebView) {
        guard miniApp.runtimeWebManifest?.backend?.servesUI == true else {
            webView.loadFileURL(entryURL, allowingReadAccessTo: folderURL)
            return
        }
        // The backend serves the page from a real http origin, so embeds and same-origin fetch work.
        webView.loadHTMLString(Self.statusPage("Starting \(miniApp.name)…"), baseURL: nil)
        let app = miniApp
        let dataDirectory = store.backendDataDirectory(for: app)
        Task { @MainActor in
            do {
                let port = try await MiniAppBackendService.shared.ensureRunning(app, dataDirectory: dataDirectory)
                webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/")!))
            } catch {
                webView.loadHTMLString(Self.statusPage(error.localizedDescription), baseURL: nil)
            }
        }
    }

    private static func statusPage(_ message: String) -> String {
        let escaped = message.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        return "<html><body style=\"font:13px -apple-system;color:#888;display:grid;place-items:center;height:90vh;white-space:pre-wrap;text-align:center\">\(escaped)</body></html>"
    }

    private var injectedBridgeScript: String {
        """
        window.orc = {
          environment: {
            kind: 'runtimeWeb',
                        version: 1,
                        permissions: \(permissionsJSONString)
                    },
                    invoke(method, params = {}) {
                        return window.webkit.messageHandlers.orcBridge.postMessage({ method, params });
                    },
                    getCapabilities() { return this.invoke('getCapabilities'); },
                    getStorageUsage() { return this.invoke('getStorageUsage'); },
                    scanStorageFolders() { return this.invoke('scanStorageFolders'); },
                    getCPUUsage() { return this.invoke('getCPUUsage'); },
                    getLargeContainerUsage() { return this.invoke('getLargeContainerUsage'); },
                    getContainerDiskUsage() { return this.invoke('getContainerDiskUsage'); },
                    getContainerUsage() { return this.invoke('getContainerUsage'); },
                    performContainerAction(params) { return this.invoke('performContainerAction', params); },
                    getMemoryUsage() { return this.invoke('getMemoryUsage'); },
                    getActiveApps(params = {}) { return this.invoke('getActiveApps', params); },
                    getClipboardHistory() { return this.invoke('getClipboardHistory'); },
                    removeClipboardItem(params) { return this.invoke('removeClipboardItem', params); },
                    performActiveAppAction(params) { return this.invoke('performActiveAppAction', params); },
                    getAppState() { return this.invoke('getAppState'); },
                    setAppState(params) { return this.invoke('setAppState', params); },
                    subscribe(method, callback, onError = console.error, interval = 3000) {
                        let stopped = false, busy = false;
                        const tick = async () => {
                            if (stopped || busy) return;
                            busy = true;
                            try { const value = await this.invoke(method); if (!stopped) callback(value); }
                            catch (error) { if (!stopped) onError(error); }
                            finally { busy = false; }
                        };
                        const timer = setInterval(tick, Math.max(1000, interval));
                        const stop = () => { stopped = true; clearInterval(timer); };
                        window.addEventListener('pagehide', stop, {once: true});
                        tick();
                        return stop;
                    },
                    onClipboardChanged(callback, onError) { return this.subscribe('getClipboardHistory', callback, onError, 1000); },
                    onActiveAppsChanged(callback, onError) { return this.subscribe('getActiveApps', callback, onError); },
                    createTask(params) {
                        return this.invoke('createTask', params);
                    },
                    listTasks(params = {}) {
                        return this.invoke('listTasks', params);
                    },
                    getTask(params) {
                        return this.invoke('getTask', params);
                    },
                    appendTask(params) {
                        return this.invoke('appendTask', params);
                    },
                    copyToClipboard(params) {
                        return this.invoke('copyToClipboard', params);
                    },
                    openURL(params) {
                        return this.invoke('openURL', params);
                    },
                    runTerminalCommand(params) {
                        return this.invoke('runTerminalCommand', params);
                    },
                    startTerminalSession(params) {
                        return this.invoke('startTerminalSession', params);
                    },
                    listTerminalSessions(params = {}) {
                        return this.invoke('listTerminalSessions', params);
                    },
                    readTerminalSession(params) {
                        return this.invoke('readTerminalSession', params);
                    },
                    sendTerminalInput(params) {
                        return this.invoke('sendTerminalInput', params);
                    },
                    stopTerminalSession(params) {
                        return this.invoke('stopTerminalSession', params);
                    },
                    reloadApps() {
                        return this.invoke('reloadApps', {});
                    },
                    backend: {
                        async fetch(path, init = {}) {
                            const r = await window.orc.invoke('backendRequest', { path, method: init.method || 'GET', headers: init.headers || {}, body: typeof init.body === 'string' ? init.body : (init.body == null ? undefined : JSON.stringify(init.body)), timeout: init.timeout });
                            const text = r.bodyEncoding === 'base64' ? atob(r.body) : r.body;
                            return { status: r.status, ok: r.status >= 200 && r.status < 300, headers: r.headers, text: async () => text, json: async () => JSON.parse(text) };
                        },
                        status() { return window.orc.invoke('getBackendStatus'); },
                        logs() { return window.orc.invoke('getBackendLogs'); },
                        restart() { return window.orc.invoke('restartBackend'); }
                    }
        };
        """
    }

        private var permissionsJSONString: String {
                let permissions = miniApp.runtimeWebManifest?.permissions.map(\.rawValue) ?? []
                guard let data = try? JSONSerialization.data(withJSONObject: permissions, options: []),
                            let string = String(data: data, encoding: .utf8) else {
                        return "[]"
                }
                return string
        }

        final class Coordinator: NSObject, WKScriptMessageHandlerWithReply, WKUIDelegate, WKNavigationDelegate {
                var store: AppStore
                var miniApp: MiniAppDefinition
        var lastSignature = ""

                init(store: AppStore, miniApp: MiniAppDefinition) {
                        self.store = store
                        self.miniApp = miniApp
                }

                // MARK: Camera / microphone requests from the page

                /// macOS kills the whole app (TCC abort) if camera or microphone is touched without a usage
                /// description in Info.plist. Check first and refuse with a log line instead of crashing.
                @available(macOS 12.0, *)
                func webView(
                        _ webView: WKWebView,
                        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                        initiatedByFrame frame: WKFrameInfo,
                        type: WKMediaCaptureType,
                        decisionHandler: @escaping (WKPermissionDecision) -> Void
                ) {
                        var keys: [String] = []
                        switch type {
                        case .camera: keys = ["NSCameraUsageDescription"]
                        case .microphone: keys = ["NSMicrophoneUsageDescription"]
                        case .cameraAndMicrophone: keys = ["NSCameraUsageDescription", "NSMicrophoneUsageDescription"]
                        @unknown default: keys = ["NSCameraUsageDescription", "NSMicrophoneUsageDescription"]
                        }
                        let missing = keys.filter { Bundle.main.object(forInfoDictionaryKey: $0) == nil }
                        guard missing.isEmpty else {
                                AppLog.error("\(miniApp.name): media capture refused, Info.plist lacks \(missing.joined(separator: ", "))")
                                decisionHandler(.deny)
                                return
                        }
                        AppLog.info("\(miniApp.name): media capture requested by \(origin.host) type=\(type.rawValue)")
                        decisionHandler(.prompt)
                }

                // MARK: Page health

                func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
                        AppLog.error("\(miniApp.name): web content process terminated, reloading")
                        webView.reload()
                }

                func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
                        AppLog.error("\(miniApp.name): navigation failed: \(error.localizedDescription)")
                }

                func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
                        AppLog.error("\(miniApp.name): load failed: \(error.localizedDescription)")
                }

                /// Native calls are allowed from the app's own files or from its own backend origin.
                private func isAppPage(_ url: URL, folder: String) -> Bool {
                        if url.isFileURL {
                                return url.resolvingSymlinksInPath().path.hasPrefix(URL(fileURLWithPath: folder).resolvingSymlinksInPath().path + "/")
                        }
                        let runtimeID = miniApp.runtimeID
                        let port = MainActor.assumeIsolated { MiniAppBackendService.shared.port(for: runtimeID) }
                        return url.scheme == "http" && url.host == "127.0.0.1" && port != nil && url.port == port
                }

                func userContentController(
                        _ userContentController: WKUserContentController,
                        didReceive message: WKScriptMessage,
                        replyHandler: @escaping (Any?, String?) -> Void
                ) {
                        guard message.frameInfo.isMainFrame,
                              let url = message.frameInfo.request.url,
                              let folder = miniApp.runtimeFolderPath,
                              isAppPage(url, folder: folder) else {
                            replyHandler(nil, "Native capabilities are only available to the local app page")
                            return
                        }
                        guard let body = message.body as? [String: Any],
                                    let method = body["method"] as? String
                        else {
                                replyHandler(nil, "Invalid bridge payload")
                                return
                        }

                        let params = body["params"] as? [String: Any] ?? [:]
                        Task { @MainActor in
                                do {
                                        if let manifest = miniApp.runtimeWebManifest, method.hasSuffix("Backend") || method.hasPrefix("getBackend") || method == "backendRequest" {
                                            let backends = MiniAppBackendService.shared
                                            let dataDirectory = store.backendDataDirectory(for: miniApp)
                                            switch method {
                                            case "backendRequest":
                                                replyHandler(try await backends.request(miniApp, dataDirectory: dataDirectory, params: params), nil)
                                            case "getBackendStatus":
                                                replyHandler(backends.status(runtimeID: miniApp.runtimeID, manifest: manifest), nil)
                                            case "getBackendLogs":
                                                replyHandler(["lines": backends.recentLogs(runtimeID: miniApp.runtimeID)], nil)
                                            case "restartBackend":
                                                if let runtimeID = miniApp.runtimeID { backends.stop(runtimeID: runtimeID) }
                                                let port = try await backends.ensureRunning(miniApp, dataDirectory: dataDirectory)
                                                replyHandler(["ok": true, "port": port], nil)
                                            default:
                                                replyHandler(nil, "Unknown backend method")
                                            }
                                            return
                                        }
                                        if method == "performActiveAppAction", ["quit", "pause"].contains(params["action"] as? String ?? "") {
                                            guard miniApp.runtimeWebManifest?.permissions.contains(.activeAppsControl) == true,
                                                  let pid = params["pid"] as? Int,
                                                  let app = store.activeApps.first(where: { Int($0.processID) == pid }),
                                                  app.processID != ProcessInfo.processInfo.processIdentifier else {
                                                replyHandler(nil, "Choose an available app with process control permission")
                                                return
                                            }
                                            let alert = NSAlert()
                                            alert.messageText = (params["action"] as? String == "quit" ? "Quit " : "Pause ") + app.name + "?"
                                            alert.informativeText = "This affects the app and its helper processes. Unsaved work or running services may be interrupted."
                                            alert.addButton(withTitle: "Cancel")
                                            alert.addButton(withTitle: "Continue")
                                            guard alert.runModal() == .alertSecondButtonReturn else {
                                                replyHandler(["ok": false, "cancelled": true], nil)
                                                return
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
                                                replyHandler(["ok": false, "cancelled": true], nil)
                                                return
                                            }
                                            result = try await ContainerToolsService.shared.execute(plan)
                                        }
                                        if method == "scanStorageFolders" {
                                            let scan = try await StorageSnapshotService.scanHome()
                                            result["folders"] = scan.folders.map { ["name": $0.name, "bytes": $0.bytes] as [String: Any] }
                                            result["incomplete"] = scan.incomplete
                                        }
                                        replyHandler(result, nil)
                                } catch {
                                        replyHandler(nil, error.localizedDescription)
                                }
                        }
                }
    }
}
