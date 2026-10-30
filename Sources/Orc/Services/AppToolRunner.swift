import Foundation
import WebKit

/// Runs an app's tool by calling the handler its page registered with `window.orc.tools.register`.
@MainActor
enum AppToolRunner {
    private final class Weak { weak var webView: WKWebView?; init(_ webView: WKWebView) { self.webView = webView } }
    private static var webViews: [UUID: Weak] = [:]

    static func register(_ webView: WKWebView, for appID: UUID) {
        webViews[appID] = Weak(webView)
    }

    static func webView(for appID: UUID) -> WKWebView? { webViews[appID]?.webView }

    /// The tool's result as text, or a readable error. Opens the app first when its page is not running.
    static func run(tool: String, arguments: String, in app: MiniAppDefinition, timeout: TimeInterval = 30) async -> (ok: Bool, text: String) {
        if webViews[app.id]?.webView == nil {
            AppStore.shared.requestedMiniAppID = app.id
        }
        let deadline = Date().addingTimeInterval(timeout)
        var lastError = "The app did not open."
        while Date() < deadline {
            if let webView = webViews[app.id]?.webView, webView.url != nil, !webView.isLoading {
                do {
                    let result = try await webView.callAsyncJavaScript(
                        "const r = await window.orc.tools._call(name, JSON.parse(args)); return r === undefined ? 'null' : JSON.stringify(r);",
                        arguments: ["name": tool, "args": arguments], in: nil, contentWorld: .page)
                    return (true, ChatShellRunner.truncated(result as? String ?? "null"))
                } catch {
                    let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
                    // A page that is still starting has not registered its tools yet.
                    if message.contains("not registered") || message.contains("orc.tools") || message.contains("undefined") {
                        lastError = message
                    } else {
                        return (false, message)
                    }
                }
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        return (false, "The app did not answer in time: \(lastError)")
    }
}
