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
      // Where a click put the caret and focus, for "I cannot put the cursor there" reports (debug level).
      function desc(n) {
        var out = [];
        for (var d = 0; n && d < 4; n = n.parentNode, d++) {
          out.push(n.nodeName + (n.id ? '#' + n.id : '') + (typeof n.className === 'string' && n.className ? '.' + n.className.split(' ').join('.') : ''));
        }
        return out.join(' < ');
      }
      document.addEventListener('mousedown', function (e) {
        var target = e.target;
        setTimeout(function () {
          var s = getSelection();
          if (allowed()) post('debug', 'click on ' + desc(target) + ' -> selection ' + (s.anchorNode ? desc(s.anchorNode) + ' @' + s.anchorOffset : 'none') + ', focus ' + desc(document.activeElement));
        }, 60);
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
