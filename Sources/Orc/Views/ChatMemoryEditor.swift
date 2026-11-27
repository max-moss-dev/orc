import SwiftUI

/// Chat → Memory: the notes every chat reply gets. "Everywhere" is the global list; the second tab is the chat's app or project.
struct ChatMemoryEditor: View {
    let memory: ChatMemory
    let localScope: ChatMemoryScope?
    let localName: String?
    @Environment(\.dismiss) private var dismiss
    @State private var scope: ChatMemoryScope = .global
    @State private var original: String?
    @State private var text = ""
    @State private var error: String?

    private var bytes: Int { text.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Memory").font(.system(size: 13, weight: .semibold))
                Text("Chat reads these notes before every reply and adds its own as it learns. One note per line.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let localScope {
                Picker("List", selection: $scope) {
                    Text("Everywhere").tag(ChatMemoryScope.global)
                    Text(localName.map { $0.replacingOccurrences(of: "the app ", with: "").replacingOccurrences(of: "the project ", with: "") } ?? "This chat")
                        .tag(localScope)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.system(size: 12.5))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .disabled(original == nil)
                    .accessibilityLabel("Memory notes")
                if text.isEmpty {
                    Text(scope == .global ? "- Prefers short answers in British English\n- Works on Instagram reels for a ceramics studio"
                                          : "- Uses the warm palette from DESIGN.md\n- Exports go to the Library tagged reel")
                        .font(.system(size: 12.5)).foregroundStyle(.tertiary)
                        .padding(.horizontal, 11).padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 180)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            if let error {
                Text(error).font(.system(size: 11)).foregroundStyle(WorkspaceChrome.destructiveColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Text("\(bytes) of \(ChatMemory.byteLimit) bytes · never stores passwords or keys")
                    .font(.system(size: 11)).foregroundStyle(bytes > ChatMemory.byteLimit ? WorkspaceChrome.destructiveColor : .secondary)
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(original == nil || text == original || bytes > ChatMemory.byteLimit)
            }
            .controlSize(.small)
        }
        .padding(16).frame(width: 360)
        .onAppear { load() }
        .onChange(of: scope) { _ in load() }
    }

    private func load() {
        error = nil
        do {
            let saved = try memory.read(scope)
            original = saved
            text = saved.trimmingCharacters(in: .newlines)
        } catch {
            original = nil
            self.error = error.localizedDescription
        }
    }

    private func save() {
        guard let original else { return }
        do {
            try memory.save(text, for: scope, replacing: original)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// Under a reply: what it remembered or forgot, each with an undo.
struct ChatMemoryChangesView: View {
    let changes: [ChatMemoryChange]
    let onToggle: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(changes) { change in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: change.action == "add" ? "brain" : "eraser")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                    (Text(change.action == "add" ? "Remembered" : "Forgot").fontWeight(.medium)
                        + Text(change.scope == "local" ? " (here only) · " : " · ") + Text(change.text))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .strikethrough(change.undone == true)
                        .lineLimit(3).textSelection(.enabled)
                    Spacer(minLength: 6)
                    Button(change.undone == true ? "Redo" : "Undo") { onToggle(change.id) }
                        .buttonStyle(SubtleButtonStyle()).font(.system(size: 11))
                        .help(change.undone == true ? "Put this change back" : "Undo this change to memory")
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}
