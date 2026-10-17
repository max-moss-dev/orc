import AppKit

/// A separate resizable image viewer keeps the compact composer unchanged.
@MainActor
final class AttachmentPreviewController: NSObject {
    static let shared = AttachmentPreviewController()
    private var window: NSWindow?
    private var scrollView: NSScrollView?
    private var imageSize = NSSize.zero

    func show(_ url: URL) {
        guard let image = NSImage(contentsOf: url) else {
            NSWorkspace.shared.open(url)
            return
        }
        if window == nil {
            let preview = ImagePreviewWindow(contentRect: NSRect(x: 0, y: 0, width: 880, height: 640),
                styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            preview.isReleasedWhenClosed = false
            preview.minSize = NSSize(width: 360, height: 280)
            let scroll = NSScrollView()
            scroll.hasHorizontalScroller = true
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.allowsMagnification = true
            scroll.minMagnification = 0.02
            scroll.maxMagnification = 8
            scroll.backgroundColor = .windowBackgroundColor
            preview.contentView = scroll
            scrollView = scroll

            let fit = NSButton(title: "Fit", target: self, action: #selector(fitImage))
            let actual = NSButton(title: "100%", target: self, action: #selector(actualSize))
            let controls = NSStackView(views: [fit, actual])
            controls.spacing = 8
            controls.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
            controls.frame = NSRect(x: 0, y: 0, width: 145, height: 28)
            let accessory = NSTitlebarAccessoryViewController()
            accessory.view = controls
            accessory.layoutAttribute = .right
            preview.addTitlebarAccessoryViewController(accessory)
            window = preview
        }
        guard let window, let scrollView else { return }
        // Use pixel dimensions so 100% displays the original image without downsampling.
        if let rep = image.representations.max(by: { $0.pixelsWide < $1.pixelsWide }), rep.pixelsWide > 0 {
            image.size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        }
        imageSize = image.size
        let view = NSImageView(frame: NSRect(origin: .zero, size: imageSize))
        view.image = image
        view.imageScaling = .scaleNone
        view.setAccessibilityLabel("Full-size attachment image")
        scrollView.magnification = 1
        scrollView.documentView = view
        window.title = url.lastPathComponent.hasPrefix("Pasted image ") ? "Clipboard image" : url.lastPathComponent
        window.representedURL = url
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        fitImage()
    }

    @objc private func fitImage() {
        guard let scrollView, imageSize.width > 0, imageSize.height > 0 else { return }
        let available = scrollView.contentView.frame.size
        let scale = min(1, min(available.width / imageSize.width, available.height / imageSize.height))
        scrollView.setMagnification(max(scrollView.minMagnification, scale), centeredAt: NSPoint(x: imageSize.width / 2, y: imageSize.height / 2))
    }

    @objc private func actualSize() {
        scrollView?.setMagnification(1, centeredAt: NSPoint(x: imageSize.width / 2, y: imageSize.height / 2))
    }
}

private final class ImagePreviewWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { close() }
}
