import AppKit

/// Grabs an area of Orc's own window: the window is captured, shown full size in a layer on top of it, and the user
/// drags the area to keep. The result is saved as a PNG for a chat attachment. Esc or a plain click cancels.
@MainActor
enum ScreenshotService {
    private static var overlay: NSWindow?

    static func capture() async -> URL? {
        guard overlay == nil,
              let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && $0 is WorkspaceWindow }) else { return nil }
        let directory = ChatConfiguration.directory.appendingPathComponent("Attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = directory.appendingPathComponent("Screenshot \(stamp).png")
        let snapshot = directory.appendingPathComponent(".snapshot-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: snapshot) }
        let windowID = CGWindowID(window.windowNumber)
        let captured = await Task.detached { run(windowID: windowID, to: snapshot) }.value
        guard captured, let image = NSImage(contentsOf: snapshot), let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }

        return await withCheckedContinuation { continuation in
            let view = SelectionView(frame: NSRect(origin: .zero, size: window.frame.size), image: cgImage)
            let cover = SelectionWindow(contentRect: window.frame, styleMask: .borderless, backing: .buffered, defer: false)
            cover.isOpaque = false
            cover.backgroundColor = .clear
            cover.level = window.level
            cover.contentView = view
            view.onFinish = { cropped in
                cover.orderOut(nil)
                window.removeChildWindow(cover)
                overlay = nil
                window.makeKeyAndOrderFront(nil)
                if let cropped, let data = NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:]),
                   (try? data.write(to: url)) != nil {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
            overlay = cover
            window.addChildWindow(cover, ordered: .above)
            cover.makeKeyAndOrderFront(nil)
            cover.makeFirstResponder(view)
        }
    }

    private nonisolated static func run(windowID: CGWindowID, to url: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-l", String(windowID), "-o", "-x", url.path]
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0 && FileManager.default.fileExists(atPath: url.path)
    }
}

private final class SelectionWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

/// The frozen picture of the window, dimmed, with the dragged area shown at full brightness.
private final class SelectionView: NSView {
    let image: CGImage
    var onFinish: ((CGImage?) -> Void)?
    private var start: NSPoint?
    private var selection: NSRect?

    init(frame: NSRect, image: CGImage) {
        self.image = image
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: bounds)
        context.restoreGState()
        let dim = NSBezierPath(rect: bounds)
        if let selection { dim.append(NSBezierPath(rect: selection)); dim.windingRule = .evenOdd }
        NSColor.black.withAlphaComponent(0.45).setFill()
        dim.fill()
        if let selection {
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: selection)
            border.lineWidth = 1
            border.stroke()
        } else {
            let hint = "Drag to select an area  ·  Esc to cancel" as NSString
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white]
            let size = hint.size(withAttributes: attributes)
            let box = NSRect(x: bounds.midX - size.width / 2 - 12, y: 20, width: size.width + 24, height: size.height + 12)
            NSColor.black.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
            hint.draw(at: NSPoint(x: box.minX + 12, y: box.minY + 6), withAttributes: attributes)
        }
    }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        selection = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = convert(event.locationInWindow, from: nil)
        selection = NSRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y))
            .intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let selection, selection.width >= 8, selection.height >= 8 else { return finish(nil) }
        let scale = CGFloat(image.width) / bounds.width
        let pixels = CGRect(x: selection.minX * scale, y: selection.minY * scale, width: selection.width * scale, height: selection.height * scale).integral
        finish(image.cropping(to: pixels))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { finish(nil) } else { super.keyDown(with: event) }
    }

    private func finish(_ result: CGImage?) {
        let callback = onFinish
        onFinish = nil
        callback?(result)
    }
}
