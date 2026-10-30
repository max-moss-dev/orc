import AppKit
import Foundation
import WebKit

/// Web surfaces: pages of other websites that a mini app opens and drives, for things an iframe cannot do (a site's own player,
/// a login). Hidden by default, with the user's one-time approval per app and site, limited to the hosts the app declares.
/// Cookies live in the shared website data store, so a login survives restarts.
@MainActor
final class WebSurfaceService: NSObject {
    static let shared = WebSurfaceService()
    static let approvalKey = "OrcWebSurfaceApprovals"
    /// Google refuses sign-in from web views that do not look like Safari.
    static let userAgentSuffix = "Version/17.4 Safari/605.1.15"

    struct SurfaceError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private final class Surface: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        let key: String
        let appID: UUID
        let surfaceID: String
        let hosts: [String]
        let webView: WKWebView
        let window: NSWindow

        init(key: String, app: MiniAppDefinition, surfaceID: String, hosts: [String]) {
            self.key = key
            self.appID = app.id
            self.surfaceID = surfaceID
            self.hosts = hosts
            let configuration = WKWebViewConfiguration()
            configuration.mediaTypesRequiringUserActionForPlayback = []
            configuration.applicationNameForUserAgent = WebSurfaceService.userAgentSuffix
            configuration.websiteDataStore = .default()
            webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 980, height: 700), configuration: configuration)
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 700),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            window.title = app.name
            window.isReleasedWhenClosed = false
            window.contentView = webView
            super.init()
            configuration.userContentController.add(self, name: "orcSurface")
            configuration.userContentController.addUserScript(WKUserScript(
                source: "window.orcSurface = { post(data) { window.webkit.messageHandlers.orcSurface.postMessage(data === undefined ? null : data); } };",
                injectionTime: .atDocumentStart, forMainFrameOnly: true))
            webView.navigationDelegate = self
            webView.uiDelegate = self
            window.delegate = self
            hide()
        }

        func allows(_ url: URL?) -> Bool {
            guard let host = url?.host?.lowercased(), url?.scheme == "https" else { return false }
            return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
        }

        /// Off screen and see-through but still a window, so the page keeps playing media.
        func hide() {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            window.orderFrontRegardless()
        }

        func show() {
            window.alphaValue = 1
            window.ignoresMouseEvents = false
            window.center()
            window.makeKeyAndOrderFront(nil)
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool { hide(); return false }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Only the page itself is limited; the frames and requests inside it are the site's own business.
            guard navigationAction.targetFrame?.isMainFrame != false, let url = navigationAction.request.url,
                  url.scheme == "https" || url.scheme == "about" else {
                decisionHandler(navigationAction.targetFrame?.isMainFrame == false ? .allow : .cancel)
                return
            }
            decisionHandler(url.scheme == "about" || allows(url) ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = navigationAction.request.url, allows(url) { webView.load(URLRequest(url: url)) }
            return nil
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard allows(message.frameInfo.request.url) else { return }
            WebSurfaceService.shared.deliver(message.body, appID: appID, surfaceID: surfaceID)
        }
    }

    private var surfaces: [String: Surface] = [:]

    private func key(_ app: MiniAppDefinition, _ id: String) -> String { "\(app.id.uuidString)/\(id)" }

    nonisolated static func isValidHost(_ host: String) -> Bool {
        host.range(of: "^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$", options: .regularExpression) != nil
    }

    private func hosts(of app: MiniAppDefinition) throws -> [String] {
        guard let manifest = app.runtimeWebManifest, manifest.permissions.contains(.webSurface) else {
            throw RuntimeBridgeDispatcher.BridgeError(code: "permission_denied", message: "This app has no web surface permission.")
        }
        let hosts = (manifest.webHosts ?? []).map { $0.lowercased() }.filter(Self.isValidHost)
        guard !hosts.isEmpty else { throw SurfaceError(message: "The app declares no web hosts.") }
        return hosts
    }

    private func approve(_ app: MiniAppDefinition, host: String) -> Bool {
        let token = "\(app.runtimeID ?? app.id.uuidString)|\(host)"
        var approved = Set(UserDefaults.standard.stringArray(forKey: Self.approvalKey) ?? [])
        if approved.contains(token) { return true }
        let alert = NSAlert()
        alert.messageText = "Let \(app.name) use \(host)?"
        alert.informativeText = "The app will open \(host) in a background web view and run scripts on that site, for example to play music. It can only visit the sites it lists. Your login stays on this Mac."
        alert.addButton(withTitle: "Don't Allow")
        alert.addButton(withTitle: "Allow")
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        approved.insert(token)
        UserDefaults.standard.set(Array(approved), forKey: Self.approvalKey)
        return true
    }

    func open(app: MiniAppDefinition, params: [String: Any]) throws -> [String: Any] {
        let allowed = try hosts(of: app)
        guard let text = params["url"] as? String, let url = URL(string: text), url.scheme == "https", let host = url.host?.lowercased(),
              allowed.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else {
            throw SurfaceError(message: "That address is not on the app's web hosts: " + allowed.joined(separator: ", "))
        }
        let id = (params["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "main"
        let rootHost = allowed.first { host == $0 || host.hasSuffix("." + $0) } ?? host
        guard approve(app, host: rootHost) else { throw SurfaceError(message: "The user did not allow \(rootHost).") }
        let k = key(app, id)
        let surface = surfaces[k] ?? { let s = Surface(key: k, app: app, surfaceID: id, hosts: allowed); surfaces[k] = s; return s }()
        if surface.webView.url?.absoluteString != url.absoluteString { surface.webView.load(URLRequest(url: url)) }
        if params["visible"] as? Bool == true { surface.show() } else if params["visible"] as? Bool == false { surface.hide() }
        return ["id": id]
    }

    private func surface(_ app: MiniAppDefinition, _ params: [String: Any]) throws -> Surface {
        _ = try hosts(of: app)
        let id = (params["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "main"
        guard let surface = surfaces[key(app, id)] else { throw SurfaceError(message: "Open the web surface first.") }
        return surface
    }

    /// Runs a script (a function body, `await` allowed) in the page and returns what it returns.
    func evaluate(app: MiniAppDefinition, params: [String: Any]) async throws -> [String: Any] {
        let surface = try surface(app, params)
        guard surface.allows(surface.webView.url) else { throw SurfaceError(message: "The page is not loaded yet.") }
        guard let script = params["script"] as? String, script.utf8.count <= 100_000 else { throw SurfaceError(message: "Missing or too large script.") }
        let value = try await surface.webView.callAsyncJavaScript(script, arguments: params["args"] as? [String: Any] ?? [:], in: nil, contentWorld: .page)
        return ["result": value ?? NSNull()]
    }

    func setVisible(_ visible: Bool, app: MiniAppDefinition, params: [String: Any]) throws -> [String: Any] {
        let surface = try surface(app, params)
        if visible { surface.show() } else { surface.hide() }
        return ["ok": true]
    }

    func status(app: MiniAppDefinition, params: [String: Any]) throws -> [String: Any] {
        let surface = try surface(app, params)
        return ["url": surface.webView.url?.absoluteString ?? NSNull(), "title": surface.webView.title ?? "", "loading": surface.webView.isLoading,
                "visible": surface.window.alphaValue > 0]
    }

    func close(app: MiniAppDefinition, params: [String: Any]) throws -> [String: Any] {
        let surface = try surface(app, params)
        discard(surface)
        return ["ok": true]
    }

    /// An app that is deleted or replaced takes its surfaces with it.
    func closeAll(appID: UUID) {
        for surface in surfaces.values where surface.appID == appID { discard(surface) }
    }

    private func discard(_ surface: Surface) {
        surface.webView.stopLoading()
        surface.webView.configuration.userContentController.removeScriptMessageHandler(forName: "orcSurface")
        surface.window.delegate = nil
        surface.window.orderOut(nil)
        surfaces[surface.key] = nil
    }

    /// A message the page posted with `window.orcSurface.post(...)`, handed to the app's own page.
    fileprivate func deliver(_ body: Any, appID: UUID, surfaceID: String) {
        guard let webView = AppToolRunner.webView(for: appID),
              let data = try? JSONSerialization.data(withJSONObject: ["id": surfaceID, "data": body], options: [.fragmentsAllowed]),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.orc && window.orc.web && window.orc.web._emit(\(json))", completionHandler: nil)
    }
}
