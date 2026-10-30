import AppKit
import SwiftUI
import WebKit

/// Serves the bundled Monaco editor to the web view from `orc-monaco://app/`, so it works offline and its workers can load.
final class MonacoSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "orc-monaco"
    private let root = Bundle.main.resourceURL?.appendingPathComponent("monaco", isDirectory: true)

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let root else { return fail(task, "The editor files are missing from this build.") }
        var path = url.path
        if path == "/" || path.isEmpty { path = "/editor.html" }
        let file = root.appendingPathComponent(String(path.dropFirst())).standardizedFileURL
        guard file.path.hasPrefix(root.standardizedFileURL.path + "/"), let data = try? Data(contentsOf: file) else {
            let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            task.didReceive(response); task.didReceive(Data()); task.didFinish()
            return
        }
        let headers = ["Content-Type": Self.mimeType(file.pathExtension), "Content-Length": "\(data.count)", "Access-Control-Allow-Origin": "*"]
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    private func fail(_ task: WKURLSchemeTask, _ message: String) {
        task.didFailWithError(FileEditorError(message: message))
    }

    private static func mimeType(_ ext: String) -> String {
        switch ext.lowercased() {
        case "html": "text/html; charset=utf-8"
        case "js", "mjs": "text/javascript; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "json": "application/json; charset=utf-8"
        case "ttf": "font/ttf"
        case "svg": "image/svg+xml"
        default: "application/octet-stream"
        }
    }
}

/// One app's editor: the tree, the open files and the Monaco page. Kept alive while its tab is open, so edits and undo history survive tab switches.
@MainActor
final class FileEditorModel: ObservableObject {
    private static var models: [UUID: FileEditorModel] = [:]

    static func model(for tabID: UUID, folder: URL) -> FileEditorModel {
        if let existing = models[tabID] { return existing }
        let model = FileEditorModel(folder: folder)
        models[tabID] = model
        return model
    }

    static func release(_ tabID: UUID) { models[tabID] = nil }

    let folder: URL
    @Published private(set) var tree: [FileNode] = []
    @Published private(set) var openFiles: [String] = []
    @Published private(set) var active: String?
    @Published private(set) var dirty: Set<String> = []
    @Published private(set) var languages: [String: String] = [:]
    /// Files that look minified, and files currently shown as formatted, read-only text.
    @Published private(set) var minified: Set<String> = []
    @Published private(set) var formatted: Set<String> = []
    @Published var error: String?
    private(set) var ready = false
    weak var web: WKWebView?
    private var pending: [() -> Void] = []
    var dark = true { didSet { if ready { call("setTheme", [dark]) } } }

    init(folder: URL) { self.folder = folder }

    var hasUnsaved: Bool { !dirty.isEmpty }

    func reloadTree() {
        let folder = folder
        Task {
            let fresh = await Task.detached { AppFileEditor.tree(in: folder) }.value
            if fresh != tree { tree = fresh }
        }
    }

    func open(_ path: String) {
        do {
            let text = try AppFileEditor.read(path, in: folder)
            if !openFiles.contains(path) { openFiles.append(path) }
            active = path
            error = nil
            whenReady { [self] in call("open", [path, text]) }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func activate(_ path: String) {
        guard openFiles.contains(path) else { return open(path) }
        active = path
        // Picks up what the agent changed on disk, unless there are edits here.
        if !dirty.contains(path), let text = try? AppFileEditor.read(path, in: folder) { call("reload", [path, text]) }
        call("show", [path])
    }

    /// Closes a file, asking first when it has unsaved edits. Returns false when the user keeps it open.
    @discardableResult
    func close(_ path: String) -> Bool {
        if dirty.contains(path), !Self.confirmDiscard([path]) { return false }
        call("close", [path])
        openFiles.removeAll { $0 == path }
        dirty.remove(path)
        minified.remove(path)
        formatted.remove(path)
        if active == path {
            active = openFiles.last
            if let active { call("show", [active]) } else { call("clear", []) }
        }
        return true
    }

    /// True when it is fine to drop this editor (nothing unsaved, or the user agreed).
    func confirmClose() -> Bool { dirty.isEmpty || Self.confirmDiscard(dirty.sorted()) }

    func saveActive() { call("saveActive", []) }

    /// Switches the active file between its real text and a formatted, read-only view of it.
    func toggleFormatted() {
        guard let path = active else { return }
        call(formatted.contains(path) ? "original" : "beautify", [path])
    }

    func refreshOpenFiles() {
        for path in openFiles where !dirty.contains(path) {
            if let text = try? AppFileEditor.read(path, in: folder) { call("reload", [path, text]) }
        }
    }

    private static func confirmDiscard(_ paths: [String]) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = paths.count == 1 ? "Discard your edits to \(paths[0])?" : "Discard your edits to \(paths.count) files?"
        alert.informativeText = paths.prefix(8).joined(separator: "\n") + "\n\nThey have not been saved."
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard")
        return alert.runModal() == .alertSecondButtonReturn
    }

    // MARK: Web page

    func handle(_ body: [String: Any]) {
        switch body["type"] as? String {
        case "ready":
            ready = true
            call("setTheme", [dark])
            let queued = pending
            pending = []
            queued.forEach { $0() }
        case "dirty":
            guard let path = body["path"] as? String else { return }
            if body["dirty"] as? Bool == true { dirty.insert(path) } else { dirty.remove(path) }
        case "minified":
            guard let path = body["path"] as? String else { return }
            if body["value"] as? Bool == true { minified.insert(path) } else { minified.remove(path) }
        case "pretty":
            guard let path = body["path"] as? String else { return }
            if body["on"] as? Bool == true { formatted.insert(path) } else { formatted.remove(path) }
        case "prettyError":
            error = body["message"] as? String
        case "language":
            if let path = body["path"] as? String, let language = body["language"] as? String { languages[path] = language }
        case "save":
            guard let path = body["path"] as? String, let text = body["text"] as? String else { return }
            do {
                try AppFileEditor.write(text, to: path, in: folder)
                error = nil
                call("markSaved", [path])
                reloadTree()
            } catch {
                self.error = "Could not save \(path): \(error.localizedDescription)"
            }
        default: break
        }
    }

    private func whenReady(_ action: @escaping () -> Void) {
        if ready { action() } else { pending.append(action) }
    }

    private func call(_ function: String, _ arguments: [Any]) {
        let run = { [weak self] in
            guard let self, let web = self.web,
                  let data = try? JSONSerialization.data(withJSONObject: arguments, options: [.fragmentsAllowed]),
                  let json = String(data: data, encoding: .utf8) else { return }
            web.evaluateJavaScript("orc.\(function).apply(null, \(json))", completionHandler: nil)
        }
        whenReady(run)
    }
}

private struct MonacoWebView: NSViewRepresentable {
    let model: FileEditorModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(MonacoSchemeHandler(), forURLScheme: MonacoSchemeHandler.scheme)
        configuration.userContentController.add(context.coordinator, name: "orcEditor")
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground")
        model.web = webView
        webView.load(URLRequest(url: URL(string: "\(MonacoSchemeHandler.scheme)://app/editor.html")!))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {}

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "orcEditor")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        weak var model: FileEditorModel?
        init(model: FileEditorModel) { self.model = model }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            Task { @MainActor in self.model?.handle(body) }
        }
    }
}

/// An app's files: a tree on the left, Monaco on the right, with tabs for the open files and ⌘S to save.
struct FileEditorView: View {
    @ObservedObject var model: FileEditorModel
    let app: MiniAppDefinition
    let selected: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var expanded: Set<String> = []
    @State private var showTree = true
    @State private var hoveredNode: String?

    var body: some View {
        HStack(spacing: 0) {
            if showTree {
                tree.frame(width: 230)
                Divider()
            }
            VStack(spacing: 0) {
                header
                Divider()
                ZStack {
                    MonacoWebView(model: model).opacity(model.active == nil ? 0 : 1)
                    if model.active == nil {
                        Text("Pick a file on the left to view or edit it.")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }
                if let error = model.error {
                    Text(error).font(.system(size: 12)).foregroundStyle(WorkspaceChrome.destructiveColor)
                        .textSelection(.enabled).padding(.horizontal, 14).padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                status
            }
        }
        .background(WorkspaceChrome.contentColor)
        .onAppear { model.dark = scheme == .dark; model.reloadTree() }
        .onChangeCompat(of: scheme) { model.dark = $0 == .dark }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if selected { model.reloadTree(); model.refreshOpenFiles() }
            }
        }
    }

    // MARK: Header with open files

    private var header: some View {
        HStack(spacing: 6) {
            Button { showTree.toggle() } label: { Image(systemName: "sidebar.left").font(.system(size: 13)) }
                .buttonStyle(ChromeButtonStyle()).foregroundStyle(.secondary).help(showTree ? "Hide files" : "Show files")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(model.openFiles, id: \.self) { path in fileTab(path) }
                }
            }
            Spacer(minLength: 0)
            if let path = model.active {
                let showing = model.formatted.contains(path)
                if showing {
                    Button("Original code") { model.toggleFormatted() }.buttonStyle(SecondaryButtonStyle())
                        .help("Go back to the real text of the file")
                } else if model.minified.contains(path) {
                    Button("Beautify") { model.toggleFormatted() }.buttonStyle(PrimaryButtonStyle(compact: true))
                        .help("This file looks minified. Show it formatted (read-only, the file is not changed).")
                } else {
                    Button("Beautify") { model.toggleFormatted() }.buttonStyle(SecondaryButtonStyle())
                        .help("Show the file formatted (read-only, the file is not changed)")
                }
            }
            Button("Save") { model.saveActive() }
                .buttonStyle(PrimaryButtonStyle(compact: true))
                .disabled(model.active.map { !model.dirty.contains($0) || model.formatted.contains($0) } ?? true)
                .help("Save the file · ⌘S")
        }
        .padding(.horizontal, 8).frame(height: 40)
    }

    private func fileTab(_ path: String) -> some View {
        let isActive = model.active == path
        let isDirty = model.dirty.contains(path)
        return HStack(spacing: 6) {
            Button { model.activate(path) } label: {
                HStack(spacing: 6) {
                    Text((path as NSString).lastPathComponent).font(.system(size: 12, weight: isActive ? .semibold : .regular)).lineLimit(1)
                    if isDirty { Circle().fill(Color.orange).frame(width: 6, height: 6) }
                }
            }
            .buttonStyle(.plain)
            Button { model.close(path) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .medium)) }
                .buttonStyle(SubtleButtonStyle()).padding(.horizontal, -3)
        }
        .padding(.leading, 10).padding(.trailing, 4).frame(height: 28)
        .foregroundStyle(isActive ? Color.primary : Color.secondary)
        .background(Color.primary.opacity(isActive ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .help(path)
    }

    private var status: some View {
        HStack(spacing: 10) {
            if let path = model.active {
                Text(path).lineLimit(1).truncationMode(.middle)
                if model.formatted.contains(path) { Text("· Formatted view, read-only").foregroundStyle(.orange) }
                Spacer(minLength: 8)
                if let language = model.languages[path] { Text(language.capitalized) }
            } else {
                Text(app.name)
                Spacer(minLength: 0)
            }
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
        .padding(.horizontal, 14).frame(height: 26)
        .overlay(alignment: .top) { Divider() }
    }

    // MARK: Tree

    private var tree: some View {
        VStack(spacing: 0) {
            HStack {
                OrcSectionTitle(app.name).lineLimit(1)
                Spacer(minLength: 0)
                Button { model.reloadTree() } label: { Image(systemName: "arrow.clockwise").font(.system(size: 11)) }
                    .buttonStyle(ChromeButtonStyle()).foregroundStyle(.secondary).help("Refresh files")
            }
            .padding(.leading, 14).padding(.trailing, 6).frame(height: 40)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(rows(model.tree, depth: 0), id: \.node.id) { row in treeRow(row.node, depth: row.depth) }
                }
                .padding(.horizontal, 6).padding(.bottom, 12)
            }
        }
    }

    private func rows(_ nodes: [FileNode], depth: Int) -> [(node: FileNode, depth: Int)] {
        nodes.flatMap { node -> [(node: FileNode, depth: Int)] in
            [(node, depth)] + (node.isDirectory && expanded.contains(node.path) ? rows(node.children ?? [], depth: depth + 1) : [])
        }
    }

    private func treeRow(_ node: FileNode, depth: Int) -> some View {
        let isActive = !node.isDirectory && model.active == node.path
        let isOpen = expanded.contains(node.path)
        return HStack(spacing: 6) {
            Image(systemName: node.isDirectory ? "chevron.right" : "doc.text")
                .font(.system(size: node.isDirectory ? 9 : 11, weight: node.isDirectory ? .semibold : .regular))
                .rotationEffect(.degrees(node.isDirectory && isOpen ? 90 : 0))
                .foregroundStyle(.secondary).frame(width: 14)
            Text(node.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if model.dirty.contains(node.path) { Circle().fill(Color.orange).frame(width: 6, height: 6) }
        }
        .padding(.leading, 8 + CGFloat(depth) * 14).padding(.trailing, 8).frame(height: 26)
        .background(Color.primary.opacity(isActive ? 0.12 : hoveredNode == node.id ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hoveredNode = $0 ? node.id : (hoveredNode == node.id ? nil : hoveredNode) }
        .onTapGesture {
            if node.isDirectory {
                if isOpen { expanded.remove(node.path) } else { expanded.insert(node.path) }
            } else {
                model.open(node.path)
            }
        }
        .accessibilityAddTraits(.isButton)
    }
}
