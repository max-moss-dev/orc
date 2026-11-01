import AppKit
import SwiftUI

/// The Orc log: what the host, app pages, app backends and tool calls reported. For finding out why something does not work.
/// Shown in the bottom dock; follows the selected app (nil: everything).
struct LogsPanel: View {
    var appKey: String?

    @State private var scope: LogQuery.Scope = .all
    @State private var minLevel: LogLevel = .info
    @State private var search = ""
    @State private var entries: [LogEntry] = []
    @State private var appKeys: [String] = []
    @State private var copied = false
    @State private var loaded = false

    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private static let timeFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private func appName(_ key: String) -> String {
        AppStore.shared.allMiniApps.first { $0.logKey == key }?.name ?? key
    }

    private var query: LogQuery {
        LogQuery(scope: scope, minLevel: minLevel, text: search.isEmpty ? nil : search, limit: 400)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Spacer()
                Button(copied ? "Copied" : "Copy") { copy() }.buttonStyle(.borderless)
                Button("Show file") { NSWorkspace.shared.activateFileViewerSelecting([LogStore.shared.fileURL]) }.buttonStyle(.borderless)
                Button("Clear") { LogStore.shared.clear(); refresh() }.buttonStyle(.borderless)
            }
            HStack(spacing: 8) {
                Picker("", selection: $scope) {
                    Text("All").tag(LogQuery.Scope.all)
                    Text("Orc").tag(LogQuery.Scope.host)
                    ForEach(appKeys, id: \.self) { key in Text(appName(key)).tag(LogQuery.Scope.app(key)) }
                }
                .labelsHidden().frame(width: 140)
                Picker("", selection: $minLevel) {
                    Text("Info").tag(LogLevel.info)
                    Text("Warnings").tag(LogLevel.warn)
                    Text("Errors").tag(LogLevel.error)
                    Text("Debug").tag(LogLevel.debug)
                }
                .labelsHidden().frame(width: 110)
                TextField("Search", text: $search).textFieldStyle(.roundedBorder)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        if entries.isEmpty {
                            Text("Nothing logged yet.").font(.system(size: 12)).foregroundStyle(.secondary).padding(.vertical, 8)
                        }
                        ForEach(entries) { entry in row(entry).id(entry.id) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: entries.last?.id) { id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            Text("Saved on this Mac in \(LogStore.shared.fileURL.path). The Orc chat can read it with the orc_logs tool. Secrets like tokens are masked.")
                .font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(2)
        }
        .padding(.horizontal, 12).padding(.bottom, 8)
        .onAppear {
            if !loaded, let appKey { scope = .app(appKey) }
            loaded = true
            refresh()
        }
        .onChange(of: appKey) { key in scope = key.map { .app($0) } ?? .all }
        .onReceive(timer) { _ in refresh() }
        .onChange(of: scope) { _ in refresh() }
        .onChange(of: minLevel) { _ in refresh() }
        .onChange(of: search) { _ in refresh() }
    }

    private func row(_ entry: LogEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(Self.timeFormat.string(from: entry.time)).foregroundStyle(.tertiary)
            Text(entry.source).foregroundStyle(.secondary).frame(width: 54, alignment: .leading)
            if scope == .all, let app = entry.app {
                Text(appName(app)).foregroundStyle(.secondary).lineLimit(1).frame(width: 70, alignment: .leading)
            }
            Text(entry.message).foregroundStyle(color(entry.level)).textSelection(.enabled)
        }
        .font(.system(size: 11, design: .monospaced))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func color(_ level: LogLevel) -> Color {
        switch level {
        case .error: return Color(red: 0.95, green: 0.4, blue: 0.35)
        case .warn: return Color(red: 0.9, green: 0.7, blue: 0.3)
        case .debug: return .secondary
        case .info: return .primary
        }
    }

    private func refresh() {
        entries = LogStore.shared.entries(query)
        appKeys = LogStore.shared.apps()
        if case .app(let key) = scope, !appKeys.contains(key) { appKeys.append(key) }
    }

    private func copy() {
        let text = LogStore.shared.format(entries, appName: appName)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
    }
}
