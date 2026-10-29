import AppKit
import SwiftUI
import WebKit

/// The background colour each open mini app paints, reported by the page itself, so the selected tab can take the same colour.
@MainActor
final class WebBackgroundTracker: ObservableObject {
    static let shared = WebBackgroundTracker()
    static let handlerName = "orcBackground"

    @Published private(set) var colors: [UUID: Color] = [:]

    func set(_ appID: UUID, css: String?) {
        let color = css.flatMap(Self.parse).map { Color(nsColor: $0) }
        guard colors[appID] != color else { return }
        colors[appID] = color
    }

    func color(for appID: UUID) -> Color? { colors[appID] }

    /// "rgb(15, 20, 32)" or "rgba(15, 20, 32, 0.9)"; nil for transparent or unreadable values.
    nonisolated static func parse(_ css: String) -> NSColor? {
        let text = css.trimmingCharacters(in: .whitespaces).lowercased()
        guard text.hasPrefix("rgb"), let open = text.firstIndex(of: "("), let close = text.firstIndex(of: ")") else { return nil }
        let parts = text[text.index(after: open)..<close]
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" })
            .compactMap { Double($0) }
        guard parts.count >= 3 else { return nil }
        let alpha = parts.count > 3 ? parts[3] : 1
        guard alpha >= 0.5 else { return nil }
        return NSColor(srgbRed: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: 1)
    }

    /// Reports `getComputedStyle` of body, then html, whenever the page settles, changes theme or restyles itself.
    static let script = """
    (function () {
      var last = null, timer = null;
      function paint(el) { return el ? getComputedStyle(el).backgroundColor : ''; }
      function report() {
        var c = paint(document.body);
        if (!c || /rgba\\(.*,\\s*0\\)$/.test(c) || c === 'transparent') c = paint(document.documentElement);
        if (/rgba\\(.*,\\s*0\\)$/.test(c) || c === 'transparent') c = '';
        if (c === last) return;
        last = c;
        window.webkit.messageHandlers.orcBackground.postMessage(c);
      }
      function soon() { clearTimeout(timer); timer = setTimeout(report, 120); }
      document.addEventListener('DOMContentLoaded', function () {
        report();
        var options = { attributes: true, attributeFilter: ['class', 'style', 'data-theme'] };
        new MutationObserver(soon).observe(document.documentElement, options);
        if (document.body) new MutationObserver(soon).observe(document.body, options);
      });
      window.addEventListener('load', function () { report(); setTimeout(report, 400); setTimeout(report, 1500); });
      if (window.matchMedia) window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', soon);
    })();
    """
}

final class WebBackgroundMessageHandler: NSObject, WKScriptMessageHandler {
    let appID: UUID
    init(appID: UUID) { self.appID = appID }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let css = message.body as? String
        let id = appID
        Task { @MainActor in WebBackgroundTracker.shared.set(id, css: css?.isEmpty == true ? nil : css) }
    }
}
