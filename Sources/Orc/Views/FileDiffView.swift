import SwiftUI

/// One line of a unified diff with its line numbers.
struct DiffRow: Identifiable, Equatable {
    enum Kind { case hunk, added, removed, context, note }
    let id: Int
    let kind: Kind
    let old: Int?
    let new: Int?
    let text: String

    /// Turns `git diff` output (hunks only) into numbered rows. Text before the first hunk is shown as a note.
    static func parse(_ diff: String) -> [DiffRow] {
        var rows: [DiffRow] = []
        var old = 0, new = 0
        var inHunk = false
        func add(_ kind: Kind, _ o: Int?, _ n: Int?, _ text: String) { rows.append(DiffRow(id: rows.count, kind: kind, old: o, new: n, text: text)) }
        var lines = diff.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        for line in lines {
            if line.hasPrefix("@@") {
                inHunk = true
                let parts = line.components(separatedBy: " ").filter { $0.hasPrefix("-") || $0.hasPrefix("+") }
                func start(_ part: String?) -> Int? { part.flatMap { Int($0.dropFirst().split(separator: ",").first ?? "") } }
                old = start(parts.first(where: { $0.hasPrefix("-") })) ?? 1
                new = start(parts.first(where: { $0.hasPrefix("+") })) ?? 1
                add(.hunk, nil, nil, line)
            } else if !inHunk {
                add(.note, nil, nil, line)
            } else if line.hasPrefix("+") {
                add(.added, nil, new, String(line.dropFirst())); new += 1
            } else if line.hasPrefix("-") {
                add(.removed, old, nil, String(line.dropFirst())); old += 1
            } else if line.hasPrefix("\\") {
                add(.note, nil, nil, line)
            } else {
                add(.context, old, new, String(line.dropFirst())); old += 1; new += 1
            }
        }
        return rows
    }
}

/// A file's unsaved changes as a full-width tab: numbered lines, no wrapping, scrolling both ways.
struct FileDiffView: View {
    let app: MiniAppDefinition
    let path: String
    /// Opens the file in the app's editor.
    var onEdit: () -> Void = {}
    @ObservedObject private var control = AppVersionControl.shared
    @State private var rows: [DiffRow]?
    @State private var reloads = 0
    /// Long lines wrap by default, so minified code is readable without sideways scrolling.
    @AppStorage("diffWrapLines") private var wrap = true

    private var change: AppFileChange? { control.state(for: app).changes.first { $0.path == path } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if change == nil {
                Text("No unsaved changes in this file.").font(.system(size: 13)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let rows {
                if rows.isEmpty {
                    Text("No text changes.").font(.system(size: 13)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    table(rows)
                }
            } else {
                OrcLoader(size: 18).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(WorkspaceChrome.contentColor)
        .task(id: "\(change.map { "\($0.status)" } ?? "gone")-\(reloads)") { await load() }
    }

    private func load() async {
        guard let change else { rows = nil; return }
        let text = await control.diff(for: change, in: app)
        rows = DiffRow.parse(text)
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let change {
                Text(Self.badge(change.status)).font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(Self.color(change.status))
            }
            Text(path).font(.system(size: 13, weight: .semibold, design: .monospaced)).lineLimit(1).truncationMode(.middle)
            Text(app.name).font(.system(size: 12)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if let rows {
                let added = rows.filter { $0.kind == .added }.count, removed = rows.filter { $0.kind == .removed }.count
                Text("+\(added)").font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(.green)
                Text("−\(removed)").font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(WorkspaceChrome.destructiveColor)
            }
            Button("Edit file", action: onEdit).buttonStyle(SecondaryButtonStyle())
                .disabled(change?.status == "deleted")
            Button { wrap.toggle() } label: {
                Image(systemName: "text.word.spacing").font(.system(size: 12))
                    .foregroundStyle(wrap ? Color.primary : Color.secondary)
            }
            .buttonStyle(ChromeButtonStyle()).help(wrap ? "Lines wrap · click to scroll sideways instead" : "Lines scroll sideways · click to wrap")
            Button { reloads += 1 } label: { Image(systemName: "arrow.clockwise").font(.system(size: 12)) }
                .buttonStyle(ChromeButtonStyle()).foregroundStyle(.secondary).help("Reload the diff")
        }
        .padding(.horizontal, 16).frame(height: 44)
    }

    private func table(_ rows: [DiffRow]) -> some View {
        let width = CGFloat(max(3, String(rows.compactMap { $0.old ?? $0.new }.max() ?? 0).count)) * 8 + 14
        return GeometryReader { geometry in
            ScrollView(wrap ? [.vertical] : [.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        HStack(alignment: .top, spacing: 0) {
                            gutter(row.old, width: width)
                            gutter(row.new, width: width)
                            Text(Self.marker(row.kind)).frame(width: 18)
                                .foregroundStyle(Self.textColor(row.kind))
                            if wrap {
                                Text(row.text.isEmpty ? " " : row.text)
                                    .foregroundStyle(Self.textColor(row.kind))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.trailing, 16)
                            } else {
                                Text(row.text.isEmpty ? " " : row.text)
                                    .foregroundStyle(Self.textColor(row.kind))
                                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                    .padding(.trailing, 24)
                            }
                        }
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(minWidth: geometry.size.width, maxWidth: wrap ? geometry.size.width : nil, minHeight: 20, alignment: .leading)
                        .padding(.vertical, 1)
                        .background(Self.tint(row.kind))
                    }
                }
                .padding(.vertical, 6)
                .frame(minHeight: geometry.size.height, alignment: .top)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
    }

    private func gutter(_ number: Int?, width: CGFloat) -> some View {
        Text(number.map(String.init) ?? "").foregroundStyle(.tertiary)
            .frame(width: width, alignment: .trailing).padding(.trailing, 6)
    }

    private static func marker(_ kind: DiffRow.Kind) -> String {
        switch kind { case .added: "+"; case .removed: "−"; default: "" }
    }

    private static func textColor(_ kind: DiffRow.Kind) -> Color {
        switch kind {
        case .hunk: .blue
        case .note: .secondary
        case .context: .primary.opacity(0.75)
        default: .primary
        }
    }

    private static func tint(_ kind: DiffRow.Kind) -> Color {
        switch kind {
        case .added: Color.green.opacity(0.14)
        case .removed: Color.red.opacity(0.14)
        case .hunk: Color.blue.opacity(0.08)
        default: .clear
        }
    }

    private static func badge(_ status: String) -> String {
        status == "new" ? "A" : status == "deleted" ? "D" : "M"
    }

    private static func color(_ status: String) -> Color {
        status == "new" ? .green : status == "deleted" ? WorkspaceChrome.destructiveColor : .orange
    }
}
