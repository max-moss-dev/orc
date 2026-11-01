import Foundation
import WebKit

/// Sends what an app page prints to the console, its uncaught errors and failed resource loads to the Orc log,
/// so a problem in an app can be read without opening the web inspector.
final class PageLogCapture: NSObject, WKScriptMessageHandler {
    static let handlerName = "orcLog"

    private let appKey: String

    init(appKey: String) { self.appKey = appKey }

    static let script = """
    (function () {
      if (window.__orcLog) return;
      window.__orcLog = true;
      function post(level, text) {
        try { window.webkit.messageHandlers.orcLog.postMessage({ level: level, text: String(text).slice(0, 2000) }); } catch (e) {}
      }
      var windowStart = Date.now(), count = 0;
      function allowed() {
        var now = Date.now();
        if (now - windowStart > 10000) { windowStart = now; count = 0; }
        return ++count <= 100;
      }
      function str(v) {
        if (v instanceof Error) return v.stack || String(v);
        if (typeof v === 'string') return v;
        try { return JSON.stringify(v); } catch (e) { return String(v); }
      }
      var levels = { log: 'info', info: 'info', debug: 'debug', warn: 'warn', error: 'error' };
      Object.keys(levels).forEach(function (name) {
        var original = console[name];
        console[name] = function () {
          try { if (allowed()) post(levels[name], Array.prototype.map.call(arguments, str).join(' ')); } catch (e) {}
          return original.apply(console, arguments);
        };
      });
      window.addEventListener('error', function (e) {
        var t = e.target;
        if (t && t !== window && (t.src || t.href)) { post('error', 'Failed to load ' + (t.src || t.href)); return; }
        post('error', (e.message || 'Error') + ' at ' + (e.filename || '') + ':' + (e.lineno || 0) + ':' + (e.colno || 0));
      }, true);
      window.addEventListener('unhandledrejection', function (e) {
        post('error', 'Unhandled promise rejection: ' + str(e.reason));
      });
    })();
    """

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let text = body["text"] as? String, !text.isEmpty else { return }
        let level = (body["level"] as? String).flatMap(LogLevel.init(rawValue:)) ?? .info
        LogStore.shared.record(level, source: "page", app: appKey, text)
    }
}
