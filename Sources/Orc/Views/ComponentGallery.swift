import AppKit
import WebKit

@MainActor
final class ComponentGallery {
    static let shared = ComponentGallery()

    private var window: NSWindow?

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        guard let resource = Bundle.main.url(forResource: "orc-components", withExtension: "html"),
              let template = try? String(contentsOf: resource, encoding: .utf8) else {
            let alert = NSAlert()
            alert.messageText = "Orc Kit gallery could not be opened."
            alert.runModal()
            return
        }
        let page = template.replacingOccurrences(of: "<!-- ORC_KIT -->", with: "<style>\(MiniAppStyleKit.source)</style>")
        let webView = WKWebView()
        webView.loadHTMLString(page, baseURL: nil)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 750),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Orc Kit"
        window.minSize = NSSize(width: 380, height: 420)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }
}
