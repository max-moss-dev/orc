import AVFoundation
import SwiftUI
import WebKit

struct RuntimeWebAppHostView: View {
    @ObservedObject var store: AppStore
    var miniApp: MiniAppDefinition
    /// False for a background tab: its page keeps running but does not track the mouse (see `OrcWebView.tracksMouse`).
    var isActive = true
    /// The zone this page fills; each zone of an app may have its own entry file (see AppSurfaces.swift).
    var surface: SurfaceZone = .main

    private var folderURL: URL? {
        guard let path = miniApp.runtimeFolderPath, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private var entryURL: URL? {
        guard let folderURL,
              let entry = miniApp.runtimeWebManifest?.entry(for: surface),
              !entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return surface == .main ? folderURL?.appendingPathComponent("index.html") : nil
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
                versionToken: miniApp.runtimeVersionToken ?? "",
                reloadCount: store.reloadCounts[miniApp.id] ?? 0,
                isActive: isActive,
                surface: surface
            )
        } else {
            CompatEmptyState(
                title: "Web App Unavailable",
                systemImage: "exclamationmark.triangle",
                description: "This runtime web app folder or entry file is missing."
            )
        }
    }
}

private struct RuntimeWebView: NSViewRepresentable {
    @ObservedObject var store: AppStore
    var miniApp: MiniAppDefinition
    var folderURL: URL
    var entryURL: URL
    /// Changes whenever a file of the app changes; the page loads again.
    var versionToken: String
    /// Changes when the page should be loaded again.
    var reloadCount: Int
    var isActive = true
    var surface: SurfaceZone = .main

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = Self.dataStore(for: miniApp)
        // Pages may play sound without a click first (an alarm from an island page, a player resuming).
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // A minimised or covered window would otherwise throttle the page's timers to about one tick in two seconds
        // (or suspend them), which stalls live status such as a timer in the island. 2 = never throttle or suspend.
        if configuration.responds(to: NSSelectorFromString("_setInactiveSchedulingPolicy:")) {
            configuration.setValue(2, forKey: "_inactiveSchedulingPolicy")
        }
        // The Web Inspector can attach to the page and its bridge, so release builds leave it off.
        #if DEBUG
        configuration.preferences.setValue(true, forKey: "developerExtrasEnabled")
        #endif
        configuration.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "orcBridge")
        configuration.userContentController.addUserScript(WKUserScript(
            source: injectedBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))

        configuration.userContentController.addUserScript(WKUserScript(
            source: SurfacePages.timerScript, injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))

        if surface != .main {
            configuration.userContentController.addUserScript(WKUserScript(
                source: SurfacePages.noSelectScript, injectionTime: .atDocumentStart, forMainFrameOnly: true
            ))
        }

        let pointerHandler = WebPointerMessageHandler()
        configuration.userContentController.add(pointerHandler, name: WebPointerStabilizer.handlerName)
        configuration.userContentController.addUserScript(WKUserScript(
            source: WebPointerStabilizer.script,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))

        // Only the main page sets the colour of the app's tab.
        if surface == .main {
            configuration.userContentController.add(WebBackgroundMessageHandler(appID: miniApp.id), name: WebBackgroundTracker.handlerName)
            configuration.userContentController.addUserScript(WKUserScript(
                source: WebBackgroundTracker.script,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            ))
        }

        configuration.userContentController.add(PageLogCapture(appKey: miniApp.logKey), name: PageLogCapture.handlerName)
        configuration.userContentController.addUserScript(WKUserScript(
            source: PageLogCapture.script, injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))

        let webView = OrcWebView(frame: .zero, configuration: configuration)
        webView.tracksMouse = isActive
        pointerHandler.webView = webView
        // Chat tools run in the main page; other zones are glanceable views of the same app.
        if surface == .main {
            AppToolRunner.register(webView, for: miniApp.id)
            let app = miniApp, store = store
            webView.menuAppID = miniApp.id
            webView.reloadAction = { Task { @MainActor in store.reloadPage(of: app) } }
        }
        if surface == .island { webView.islandAppID = miniApp.id }
        SurfacePages.register(webView, appID: miniApp.id, zone: surface)
        webView.uiDelegate = context.coordinator
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = true
        load(entryURL: entryURL, folderURL: folderURL, into: webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        (webView as? OrcWebView)?.tracksMouse = isActive
        let coordinator = context.coordinator
        coordinator.store = store
        coordinator.miniApp = miniApp
        let signature = entryURL.path + "::\(reloadCount)::" + versionToken
        guard coordinator.lastSignature != signature else {
            if coordinator.loadedVersionToken != versionToken {
                let id = miniApp.id, store = store
                DispatchQueue.main.async { store.markStale(id) }
            }
            return
        }
        coordinator.lastSignature = signature
        coordinator.loadedVersionToken = versionToken
        load(entryURL: entryURL, folderURL: folderURL, into: webView)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "orcBridge", contentWorld: .page)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: WebPointerStabilizer.handlerName)
        if coordinator.surface == .main {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: WebBackgroundTracker.handlerName)
        }
        webView.configuration.userContentController.removeScriptMessageHandler(forName: PageLogCapture.handlerName)
        MainActor.assumeIsolated { SurfacePages.unregister(webView) }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, miniApp: miniApp, surface: surface)
    }

    /// Each app keeps its own cookies and local storage, so one app cannot read what another saved.
    /// Per-app stores need macOS 14; on 13 apps share the default store.
    private static func dataStore(for app: MiniAppDefinition) -> WKWebsiteDataStore {
        if #available(macOS 14.0, *) { return WKWebsiteDataStore(forIdentifier: app.id) }
        return .default()
    }

    private func load(entryURL: URL, folderURL: URL, into webView: WKWebView) {
        // The page's own scripts and styles are separate files; drop WebKit's cached copies so a changed one is read again.
        // Local storage and cookies stay.
        webView.configuration.websiteDataStore.removeData(ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache], modifiedSince: .distantPast) {}
        guard miniApp.runtimeWebManifest?.backend?.servesUI == true else {
            webView.loadFileURL(entryURL, allowingReadAccessTo: folderURL)
            return
        }
        // The backend serves the page from a real http origin, so embeds and same-origin fetch work.
        webView.loadHTMLString(Self.statusPage("Starting \(miniApp.name)…"), baseURL: nil)
        let app = miniApp
        let dataDirectory = store.backendDataDirectory(for: app)
        // The backend can be slow to accept, or die between start and load: retry the load a few times (restarting a backend
        // that does not answer) instead of leaving "Starting…" on screen.
        func attempt(_ number: Int) {
            Task { @MainActor in
                do {
                    if number >= 2, let id = app.runtimeID { MiniAppBackendService.shared.stop(runtimeID: id) }
                    let port = try await MiniAppBackendService.shared.ensureRunning(app, dataDirectory: dataDirectory)
                    let path = surface == .main ? "" : (app.runtimeWebManifest?.entry(for: surface) ?? "")
                    (webView.navigationDelegate as? Coordinator)?.onLoadFailure = { error in
                        if number < 3 {
                            AppLog.warn("Load failed (try \(number) of 3), retrying: \(error.localizedDescription)", source: "web", app: app.logKey)
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: UInt64(number) * 700_000_000)
                                attempt(number + 1)
                            }
                        } else {
                            webView.loadHTMLString(Self.statusPage("\(app.name) did not load: \(error.localizedDescription)\nUse Reload in the right-click menu to try again."), baseURL: nil)
                        }
                    }
                    webView.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/" + path)!))
                } catch {
                    if number < 3 {
                        try? await Task.sleep(nanoseconds: UInt64(number) * 700_000_000)
                        attempt(number + 1)
                    } else {
                        webView.loadHTMLString(Self.statusPage(error.localizedDescription), baseURL: nil)
                    }
                }
            }
        }
        attempt(1)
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
                        permissions: \(permissionsJSONString),
                        device: 'mac',
                        surface: '\(surface.rawValue)'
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
                    getAppIcon(params) { return this.invoke('getAppIcon', params); },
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
                    notify(titleOrParams, body) {
                        return this.invoke('notify', typeof titleOrParams === 'string' ? { title: titleOrParams, body: body || '' } : titleOrParams);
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
                    web: {
                        listeners: {},
                        open(options) { return window.orc.invoke('webOpen', options || {}); },
                        async eval(id, script, args) { return (await window.orc.invoke('webEval', { id, script, args: args || {} })).result; },
                        show(id) { return window.orc.invoke('webShow', { id }); },
                        hide(id) { return window.orc.invoke('webHide', { id }); },
                        status(id) { return window.orc.invoke('webStatus', { id }); },
                        close(id) { return window.orc.invoke('webClose', { id }); },
                        on(id, callback) {
                            (this.listeners[id] = this.listeners[id] || new Set()).add(callback);
                            return () => this.listeners[id].delete(callback);
                        },
                        _emit(message) { for (const callback of this.listeners[message.id] || []) { try { callback(message.data); } catch (e) { console.error(e); } } }
                    },
                    surfaces: {
                        listeners: new Set(),
                        list() { return window.orc.invoke('getSurfaces'); },
                        post(data, zone) { return window.orc.invoke('surfacePost', { data, zone, from: window.orc.environment.surface }); },
                        on(callback) { this.listeners.add(callback); return () => this.listeners.delete(callback); }
                    },
                    surface(zone) {
                        const orc = window.orc;
                        return {
                            zone,
                            update(content) { return orc.invoke('surfaceUpdate', Object.assign({}, content || {}, { zone })); },
                            end(id) { return orc.invoke('surfaceEnd', id == null ? { zone } : { zone, id: String(id) }); },
                            tracked() { return orc.invoke('surfaceTracked', { zone }).then(r => !!(r && r.tracked)); },
                            resize(size) { return orc.invoke('surfaceResize', Object.assign({}, typeof size === 'number' ? { height: size } : (size || {}), { zone })); },
                            fly(rect, content) {
                                const r = rect && typeof rect.getBoundingClientRect === 'function' ? rect.getBoundingClientRect() : (rect || {});
                                return orc.invoke('surfaceFly', { zone, x: r.left ?? r.x, y: r.top ?? r.y, width: r.width, height: r.height, content: content || null }).then(r => !!(r && r.flew));
                            },
                            post(data) { return orc.surfaces.post(data, zone); },
                            on(type, callback) {
                                return orc.surfaces.on(event => { if (event.type === type && (event.data || {}).zone === zone) callback(event.data || {}); });
                            }
                        };
                    },
                    get island() { return this.surface('island'); },
                    app: { open() { return window.orc.invoke('openSelf'); } },
                    connections: {
                        status(id) { return window.orc.invoke('connectorStatus', { id }); },
                        request(id, options = {}) {
                            return window.orc.invoke('connectorRequest', { id, method: options.method || 'GET', path: options.path || '', query: options.query || {}, body: options.body == null ? null : options.body });
                        }
                    },
                    media: {
                        put(data, options = {}) { return window.orc.invoke('mediaPut', Object.assign({}, options, { data })).then(r => r.item); },
                        importFile(path, options = {}) { return window.orc.invoke('mediaImport', Object.assign({}, options, { path })); },
                        list(options) { return window.orc.invoke('mediaList', options || {}); },
                        get(id) { return window.orc.invoke('mediaGet', { id }); },
                        update(id, changes) { return window.orc.invoke('mediaUpdate', Object.assign({}, changes || {}, { id })).then(r => r.item); },
                        delete(id) { return window.orc.invoke('mediaDelete', { id }); },
                        listCollections(options = {}) { return window.orc.invoke('mediaListCollections', options).then(r => r.collections); },
                        createCollection(name, options = {}) { return window.orc.invoke('mediaCreateCollection', Object.assign({}, options, { name })).then(r => r.collection); },
                        renameCollection(id, name) { return window.orc.invoke('mediaRenameCollection', { id, name }).then(r => r.collection); },
                        deleteCollection(id) { return window.orc.invoke('mediaDeleteCollection', { id }); },
                        updateCollection(id, changes) { return window.orc.invoke('mediaRenameCollection', Object.assign({}, changes || {}, { id })).then(r => r.collection); },
                        setMembership(id, itemId, included) { return window.orc.invoke('mediaSetMembership', Array.isArray(itemId) ? { id, itemIds: itemId, included } : { id, itemId, included }).then(r => r.collection); },
                        addLink(url, options = {}) { return window.orc.invoke('mediaAddLink', Object.assign({}, options, { url })).then(r => r.item); },
                        linkPreview(url) { return window.orc.invoke('mediaLinkPreview', { url }); },
                        publicUrl(id) { return window.orc.invoke('mediaPublicUrl', { id }); },
                        closePublicUrls(id) { return window.orc.invoke('mediaClosePublicUrls', id ? { id } : {}); }
                    },
                    ai: {
                        generateImage(options) { return window.orc.invoke('generateImage', options || {}); }
                    },
                    settings: {
                        values: \(settingsJSONString),
                        listeners: new Set(),
                        get(id) { return this.values[id]; },
                        all() { return Object.assign({}, this.values); },
                        set(id, value) { return window.orc.invoke('setSetting', { id, value }); },
                        on(callback) { this.listeners.add(callback); return () => this.listeners.delete(callback); }
                    },
                    _surfaceEvent(event) {
                        if (event.type === 'settings' && event.data) {
                            const settings = this.settings;
                            settings.values[event.data.id] = event.data.value;
                            for (const callback of settings.listeners) { try { callback(event.data.id, event.data.value, settings.all()); } catch (e) { console.error(e); } }
                        }
                        for (const callback of this.surfaces.listeners) { try { callback(event); } catch (e) { console.error(e); } }
                    },
                    tools: {
                        handlers: {},
                        register(name, handler) { this.handlers[name] = handler; },
                        async _call(name, args) {
                            const handler = this.handlers[name];
                            if (!handler) throw new Error('Tool not registered by the page: ' + name);
                            return await handler(args || {});
                        }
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

        private var settingsJSONString: String {
                let values = store.appSettingValues(miniApp).mapValues(\.json)
                guard let data = try? JSONSerialization.data(withJSONObject: values, options: []),
                            let string = String(data: data, encoding: .utf8) else {
                        return "{}"
                }
                return string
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
                let surface: SurfaceZone
        var lastSignature = ""
        var loadedVersionToken: String?

                init(store: AppStore, miniApp: MiniAppDefinition, surface: SurfaceZone) {
                        self.store = store
                        self.miniApp = miniApp
                        self.surface = surface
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
                                AppLog.error("Media capture refused, Info.plist lacks \(missing.joined(separator: ", "))", source: "web", app: miniApp.logKey)
                                decisionHandler(.deny)
                                return
                        }
                        AppLog.info("Media capture requested by \(origin.host) type=\(type.rawValue)", source: "web", app: miniApp.logKey)
                        decisionHandler(.prompt)
                }

                // MARK: Files: <input type="file"> and downloads

                func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
                        let app = miniApp.logKey
                        MainActor.assumeIsolated { WebFileTransfers.chooseFiles(parameters, from: webView, app: app, completion: completionHandler) }
                }

                func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
                        let download = MainActor.assumeIsolated { WebFileTransfers.shouldDownload(navigationAction) }
                        decisionHandler(download ? .download : .allow)
                }

                func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
                        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
                }

                func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
                        let app = miniApp.logKey
                        MainActor.assumeIsolated { WebFileTransfers.adopt(download, app: app) }
                }

                func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
                        let app = miniApp.logKey
                        MainActor.assumeIsolated { WebFileTransfers.adopt(download, app: app) }
                }

                // MARK: Page health

                func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
                        AppLog.error("Web content process terminated, reloading", source: "web", app: miniApp.logKey)
                        webView.reload()
                }

                func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                        if webView.url?.host == "127.0.0.1" { onLoadFailure = nil }
                }

                func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
                        AppLog.error("Navigation failed: \(error.localizedDescription)", source: "web", app: miniApp.logKey)
                }

                /// Set while the page is served by a backend: called when its load fails, so the load can be retried.
                var onLoadFailure: ((Error) -> Void)?

                func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
                        AppLog.error("Load failed: \(error.localizedDescription)", source: "web", app: miniApp.logKey)
                        if (error as NSError).code != NSURLErrorCancelled, webView.url?.isFileURL != true { onLoadFailure?(error) }
                }

                /// Native calls are allowed from the app's own files or from its own backend origin.
                private func isAppPage(_ url: URL, folder: String) -> Bool {
                        if url.isFileURL {
                                return url.resolvingSymlinksInPath().path.hasPrefix(URL(fileURLWithPath: folder).resolvingSymlinksInPath().path + "/")
                        }
                        let runtimeID = miniApp.runtimeID
                        // The backend's current port, or one it had earlier in this run (a page loaded before a restart).
                        let own = MainActor.assumeIsolated { MiniAppBackendService.shared.isOwnPort(url.port, runtimeID: runtimeID) }
                        return url.scheme == "http" && url.host == "127.0.0.1" && own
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
                        // Needs the page's own web view, so it is handled here rather than in the dispatcher.
                        if method == "surfaceFly" {
                                let webView = message.webView
                                let declared = miniApp.runtimeWebManifest?.surface(.island) != nil
                                let number = { (key: String) in (params[key] as? NSNumber)?.doubleValue ?? 0 }
                                let rect = CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height"))
                                let appID = miniApp.id
                                guard declared, let webView else { replyHandler(["flew": false], nil); return }
                                // Held right away, before the status the page sends next is handled: it shows as the card lands.
                                // A status given with the call is what the card lands as, unless the app sends a newer one.
                                let landing = (params["content"] as? [String: Any]).flatMap { content in
                                        (try? IslandContent(params: content)).map { (IslandContent.key(from: content), $0) }
                                }
                                let token = MainActor.assumeIsolated { IslandService.shared.holdForFlight(appID, landing: landing) }
                                Task { @MainActor in
                                        replyHandler(["flew": await IslandFlight.fly(from: webView, appID: appID, token: token, pageRect: rect)], nil)
                                }
                                return
                        }
                        Task { @MainActor in
                                do {
                                        replyHandler(try await RuntimeBridgeDispatcher.call(method: method, params: params, miniApp: miniApp, store: store), nil)
                                } catch {
                                        replyHandler(nil, error.localizedDescription)
                                }
                        }
                }
    }
}
