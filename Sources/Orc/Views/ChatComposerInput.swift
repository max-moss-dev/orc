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

/// Typing "- " (or "* ") at the start of a line turns it into a bullet, and a new line inside a bullet continues the list.
/// An empty bullet followed by a new line ends it. Pure functions over the text so the editing rules are testable.
enum ComposerListFormat {
    static let bullet = "• "

    /// The edit for typing a space right after a lone "-" or "*" at the start of its line (indent allowed).
    static func bulletEdit(in text: String, caret: Int) -> (range: NSRange, replacement: String)? {
        let ns = text as NSString
        guard caret >= 1, caret <= ns.length else { return nil }
        let line = ns.lineRange(for: NSRange(location: caret - 1, length: 0))
        let before = ns.substring(with: NSRange(location: line.location, length: caret - line.location))
        let trimmed = before.trimmingCharacters(in: .whitespaces)
        guard trimmed == "-" || trimmed == "*" else { return nil }
        let indent = String(before.prefix { $0 == " " || $0 == "\t" })
        return (NSRange(location: line.location, length: caret - line.location), indent + bullet)
    }

    /// The edit for a new line (Shift+Return) when the caret is in a bullet line: continue it, or end the list when it is empty.
    static func newlineEdit(in text: String, caret: Int) -> (range: NSRange, replacement: String)? {
        let ns = text as NSString
        guard caret >= 0, caret <= ns.length else { return nil }
        let line = ns.lineRange(for: NSRange(location: max(0, min(caret, ns.length - (caret == ns.length && caret > 0 ? 1 : 0))), length: 0))
        let current = ns.substring(with: NSRange(location: line.location, length: caret - line.location))
        let indent = String(current.prefix { $0 == " " || $0 == "\t" })
        let rest = current.dropFirst(indent.count)
        if let marker = numberMarker(String(rest)) {
            if rest == Substring(marker.prefix) {
                return (NSRange(location: line.location, length: caret - line.location), "")
            }
            return (NSRange(location: caret, length: 0), "\n" + indent + "\(marker.number + 1). ")
        }
        guard rest.hasPrefix(bullet) else { return nil }
        if rest == bullet[...] {
            return (NSRange(location: line.location, length: caret - line.location), "")
        }
        return (NSRange(location: caret, length: 0), "\n" + indent + bullet)
    }

    /// "12. " at the start of a line: its number and the prefix text.
    static func numberMarker(_ line: String) -> (number: Int, prefix: String)? {
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 6, line.dropFirst(digits.count).hasPrefix(". "), let number = Int(digits) else { return nil }
        return (number, "\(digits). ")
    }
}

enum MentionKey {
    case up, down, accept, cancel

    init?(keyCode: UInt16) {
        switch keyCode {
        case 126: self = .up
        case 125: self = .down
        case 36, 76, 48: self = .accept
        case 53: self = .cancel
        default: return nil
        }
    }
}

struct MentionInsertion: Equatable {
    let id = UUID()
    let text: String
}

struct ChatComposerInput: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    @Binding var focused: Bool
    /// Bump to pull keyboard focus back into the field (after send, new chat).
    var focusRequest = 0
    var onPasteImage: (NSPasteboard) -> Bool
    var onSubmit: () -> Void
    /// The "@word" at the caret (nil when there is none), so the host can show its list.
    var onMention: (String?) -> Void = { _ in }
    /// While the host's "@" list is showing: gets arrow keys, return, tab and escape first; true when it used the key.
    var onMentionKey: (MentionKey) -> Bool = { _ in false }
    /// Replaces the "@word" at the caret; a new `id` applies once.
    var insertion: MentionInsertion?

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
        // White in dark mode (black in light), not the thin system accent line.
        input.insertionPointColor = .labelColor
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
        input.setAccessibilityLabel("Message")
        input.string = text
        input.onPasteImage = onPasteImage
        input.onSubmit = onSubmit
        input.onMentionKey = { [weak coordinator = context.coordinator] key in coordinator?.parent.onMentionKey(key) ?? false }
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
        if input.string != text {
            input.string = text
            input.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            coordinator.measure()
        }
        if let insertion, insertion.id != coordinator.lastInsertion {
            coordinator.lastInsertion = insertion.id
            coordinator.apply(insertion)
        }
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
        var lastInsertion: UUID?
        private var pendingMeasure: DispatchWorkItem?
        init(parent: ChatComposerInput) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let input else { return }
            parent.text = input.string
            measure()
            reportMention()
        }

        func textViewDidChangeSelection(_ notification: Notification) { reportMention() }

        private func reportMention() {
            guard let input else { return }
            let found = ComposerMention.query(in: input.string, caret: input.selectedRange().location)
            DispatchQueue.main.async { [weak self] in self?.parent.onMention(found?.query) }
        }

        func apply(_ insertion: MentionInsertion) {
            guard let input, let found = ComposerMention.query(in: input.string, caret: input.selectedRange().location) else { return }
            input.insertText(insertion.text, replacementRange: found.range)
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
    var onMentionKey: ((MentionKey) -> Bool)?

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
        // The window offers key equivalents to every view, not only the focused one. Without this check an
        // image ⌘V meant for a mini app's web view would be taken by the chat input.
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "v",
           window?.firstResponder === self, attachClipboardImage() {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if onMentionKey?(.cancel) == true { return }
        super.cancelOperation(sender)
    }

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), let key = MentionKey(keyCode: event.keyCode), onMentionKey?(key) == true { return }
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn, !event.modifierFlags.contains(.shift), !hasMarkedText() {
            onSubmit?()
            return
        }
        if isReturn, event.modifierFlags.contains(.shift), !hasMarkedText(), selectedRange().length == 0,
           let edit = ComposerListFormat.newlineEdit(in: string, caret: selectedRange().location) {
            insertText(edit.replacement, replacementRange: edit.range)
            return
        }
        super.keyDown(with: event)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        if let typed = string as? String, typed == " ", !hasMarkedText(), selectedRange().length == 0,
           replacementRange.location == NSNotFound,
           let edit = ComposerListFormat.bulletEdit(in: self.string, caret: selectedRange().location) {
            super.insertText(edit.replacement, replacementRange: edit.range)
            return
        }
        super.insertText(string, replacementRange: replacementRange)
    }

    /// macOS draws the caret as its own thin, blinking view (NSTextInsertionIndicator). It is hidden and a steady
    /// two-point caret is drawn here instead: white in dark mode, black in light mode.
    private func hideSystemCaret() {
        for view in subviews where String(describing: type(of: view)).contains("InsertionIndicator") { view.alphaValue = 0 }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        hideSystemCaret()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        hideSystemCaret()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        hideSystemCaret()
        guard isEditable, window?.isKeyWindow == true, window?.firstResponder === self,
              selectedRange().length == 0, let window else { return }
        let screen = firstRect(forCharacterRange: selectedRange(), actualRange: nil)
        guard !screen.isNull, !screen.isInfinite else { return }
        let local = convert(window.convertFromScreen(screen), from: nil)
        NSColor.labelColor.setFill()
        NSRect(x: local.minX, y: local.minY, width: 2, height: local.height).fill()
    }

    private var clickMonitor: Any?

    /// A click anywhere else in the window ends the typing: SwiftUI content around the input does not take focus
    /// by itself, so the caret would stay and keys would still land here. Clicks that land on another field or
    /// control still give it focus right after.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor); self.clickMonitor = nil }
        guard window != nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let window = self.window, event.window === window, window.firstResponder === self,
                  !self.hasMarkedText() else { return event }
            let point = self.convert(event.locationInWindow, from: nil)
            if !self.bounds.contains(point) { window.makeFirstResponder(nil) }
            return event
        }
    }

    deinit { if let clickMonitor { NSEvent.removeMonitor(clickMonitor) } }

    override func layout() { super.layout(); onResize?() }
    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result { onFocus?(true); needsDisplay = true }
        return result
    }
    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { onFocus?(false); needsDisplay = true }
        return result
    }
}
