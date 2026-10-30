import AppKit
import SwiftUI

/// The launcher's search box. A native text field so Tab can be taken for walking through the apps
/// (the focus stays in the field), Return opens the highlighted app and the caret blinks as usual.
struct LauncherSearchField: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    var placeholder: String
    /// +1 for Tab, -1 for Shift-Tab.
    var onTab: (Int) -> Void
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = placeholder
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.lineBreakMode = .byClipping
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Find an app")
        field.stringValue = text
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if field.stringValue != text, field.currentEditor() == nil || (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = text
        }
        let editing = field.currentEditor() != nil
        if focused && !editing {
            DispatchQueue.main.async { [weak field] in
                guard let field, !field.isHiddenOrHasHiddenAncestor else { return }
                field.window?.makeFirstResponder(field)
            }
        } else if !focused && editing {
            DispatchQueue.main.async { [weak field] in
                guard let field, field.currentEditor() != nil else { return }
                field.window?.makeFirstResponder(nil)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: LauncherSearchField
        init(parent: LauncherSearchField) { self.parent = parent }

        func controlTextDidBeginEditing(_ notification: Notification) { setFocus(true) }
        func controlTextDidEndEditing(_ notification: Notification) { setFocus(false) }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        private func setFocus(_ value: Bool) {
            DispatchQueue.main.async { [self] in
                if parent.focused != value { parent.focused = value }
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertTab(_:)): parent.onTab(1)
            case #selector(NSResponder.insertBacktab(_:)): parent.onTab(-1)
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit()
            default: return false
            }
            return true
        }
    }
}
