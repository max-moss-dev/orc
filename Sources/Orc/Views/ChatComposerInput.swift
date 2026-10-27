import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Images become attachments; ordinary clipboard text keeps native editing behavior.
enum ClipboardImageAttachment {
    private static let bitmapTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg"), .init("public.heic")]

    private static func imageFiles(in pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
    }

    static func containsImage(in pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: bitmapTypes) != nil
            || !imageFiles(in: pasteboard).isEmpty
            || pasteboard.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    static func save(from pasteboard: NSPasteboard, directory: URL) throws -> [URL] {
        let images: [NSImage]
        let urls = imageFiles(in: pasteboard)
        if !urls.isEmpty {
            images = try urls.map { url in
                guard let image = NSImage(contentsOf: url) else { throw CocoaError(.fileReadCorruptFile) }
                return image
            }
        } else if let type = pasteboard.availableType(from: bitmapTypes), let data = pasteboard.data(forType: type) {
            guard let image = NSImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
            images = [image]
        } else {
            images = pasteboard.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage] ?? []
        }
        guard !images.isEmpty else { return [] }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var saved: [URL] = []
        do {
            for image in images {
                guard let tiff = image.tiffRepresentation,
                      let bitmap = NSBitmapImageRep(data: tiff),
                      let png = bitmap.representation(using: .png, properties: [:]) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let url = directory.appendingPathComponent("Pasted image \(UUID().uuidString).png")
                try png.write(to: url, options: .atomic)
                saved.append(url)
            }
            return saved
        } catch {
            for url in saved { try? FileManager.default.removeItem(at: url) }
            throw error
        }
    }
}

struct ChatComposerInput: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    @Binding var focused: Bool
    /// Bump to pull keyboard focus back into the field (after send, new chat).
    var focusRequest = 0
    var onPasteImage: (NSPasteboard) -> Bool
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let input = ComposerTextView()
        input.delegate = context.coordinator
        input.font = .systemFont(ofSize: 15)
        input.textColor = .labelColor
        input.drawsBackground = false
        input.isRichText = false
        input.importsGraphics = false
        input.allowsUndo = true
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.textContainerInset = NSSize(width: 0, height: 2)
        input.textContainer?.lineFragmentPadding = 0
        input.textContainer?.widthTracksTextView = true
        input.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        input.setAccessibilityLabel("Work with Codex")
        input.string = text
        input.onPasteImage = onPasteImage
        input.onSubmit = onSubmit
        input.onResize = { [weak coordinator = context.coordinator] in coordinator?.measure() }
        input.onFocus = { [weak coordinator = context.coordinator] value in
            DispatchQueue.main.async {
                guard let coordinator, coordinator.parent.focused != value else { return }
                coordinator.parent.focused = value
            }
        }
        scroll.documentView = input
        context.coordinator.input = input
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let input = coordinator.input else { return }
        input.onPasteImage = onPasteImage
        input.onSubmit = onSubmit
        if input.string != text { input.string = text; coordinator.measure() }
        if focused && !coordinator.lastFocus {
            DispatchQueue.main.async { [weak input] in
                guard let input, !input.isHiddenOrHasHiddenAncestor else { return }
                input.window?.makeFirstResponder(input)
            }
        }
        coordinator.lastFocus = focused
        if focusRequest != coordinator.lastFocusRequest {
            coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async { [weak input] in
                guard let input, !input.isHiddenOrHasHiddenAncestor else { return }
                input.window?.makeFirstResponder(input)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ChatComposerInput
        weak var input: ComposerTextView?
        var lastFocus = false
        var lastFocusRequest = 0
        private var pendingMeasure: DispatchWorkItem?
        init(parent: ChatComposerInput) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let input else { return }
            parent.text = input.string
            measure()
        }

        func measure() {
            // SwiftUI measures several temporary widths. Only publish a height once layout settles.
            pendingMeasure?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let input = self.input, input.bounds.width > 1,
                      let container = input.textContainer, let layout = input.layoutManager else { return }
                layout.ensureLayout(for: container)
                let next = min(132, max(23, ceil(layout.usedRect(for: container).height + 4)))
                if abs(self.parent.height - next) > 0.5 { self.parent.height = next }
            }
            pendingMeasure = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: work)
        }
    }
}

final class ComposerTextView: NSTextView {
    var onPasteImage: ((NSPasteboard) -> Bool)?
    var onSubmit: (() -> Void)?
    var onResize: (() -> Void)?
    var onFocus: ((Bool) -> Void)?

    // Injectable for regression checks without changing the user's clipboard.
    var pasteboardProvider: () -> NSPasteboard = { .general }

    private func attachClipboardImage() -> Bool {
        guard isEditable, ClipboardImageAttachment.containsImage(in: pasteboardProvider()) else { return false }
        return onPasteImage?(pasteboardProvider()) == true
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        let pasteActions = ["paste:", "pasteAsPlainText:", "pasteAsRichText:"]
        if let action = item.action, pasteActions.contains(NSStringFromSelector(action)),
           isEditable, onPasteImage != nil, ClipboardImageAttachment.containsImage(in: pasteboardProvider()) {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }

    override func paste(_ sender: Any?) {
        if attachClipboardImage() { return }
        super.paste(sender)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        if attachClipboardImage() { return }
        super.pasteAsPlainText(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "v", attachClipboardImage() {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 36 || event.keyCode == 76), !event.modifierFlags.contains(.shift), !hasMarkedText() {
            onSubmit?()
            return
        }
        super.keyDown(with: event)
    }

    override func layout() { super.layout(); onResize?() }
    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result { onFocus?(true) }
        return result
    }
    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { onFocus?(false) }
        return result
    }
}
