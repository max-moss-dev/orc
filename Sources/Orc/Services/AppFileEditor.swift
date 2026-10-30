import Foundation

/// A file or folder in an app's folder, for the editor's file tree.
struct FileNode: Identifiable, Equatable {
    /// Path relative to the app folder; unique.
    var id: String { path }
    let path: String
    let name: String
    let isDirectory: Bool
    var children: [FileNode]?
}

struct FileEditorError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Reads and writes the text files of one app folder, never outside it.
enum AppFileEditor {
    static let maxBytes = 2_000_000
    /// Folders the tree leaves out: version control, dependencies and Orc's own scratch space.
    static let hiddenNames: Set<String> = [".git", "node_modules", ".DS_Store", "__pycache__", ".build"]

    static func isHidden(_ name: String) -> Bool { hiddenNames.contains(name) || name.hasPrefix(".staging-") }

    /// The file for a path relative to `folder`. Refuses anything that leaves the folder, also through symlinks.
    static func resolve(_ relative: String, in folder: URL) throws -> URL {
        guard !relative.isEmpty, !relative.hasPrefix("/") else { throw FileEditorError(message: "That is not a file in this app.") }
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        let candidate = root.appendingPathComponent(relative).standardizedFileURL
        // The nearest existing ancestor must also resolve inside the folder, so a symlink cannot lead out of it.
        var existing = candidate
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != root.path { existing = existing.deletingLastPathComponent() }
        let resolved = existing.resolvingSymlinksInPath().standardizedFileURL.path
        let inside = { (path: String) in path == root.path || path.hasPrefix(root.path + "/") }
        guard inside(candidate.path), inside(resolved) else { throw FileEditorError(message: "That file is outside the app folder.") }
        return candidate
    }

    static func read(_ relative: String, in folder: URL) throws -> String {
        let url = try resolve(relative, in: folder)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw FileEditorError(message: "The file does not exist any more.")
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxBytes else {
            throw FileEditorError(message: "This file is \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)); the editor opens files up to 2 MB.")
        }
        let data = try Data(contentsOf: url)
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw FileEditorError(message: "This looks like a binary file, so it is not opened as text.")
        }
        return text
    }

    static func write(_ text: String, to relative: String, in folder: URL) throws {
        let url = try resolve(relative, in: folder)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// The folder's tree, folders first and then files, each sorted by name. Large folders are cut off at `limit` entries.
    static func tree(in folder: URL, limit: Int = 3000) -> [FileNode] {
        var count = 0
        func list(_ directory: URL, prefix: String) -> [FileNode] {
            let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
            let nodes: [FileNode] = items.compactMap { url in
                let name = url.lastPathComponent
                guard !isHidden(name), count < limit else { return nil }
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isSymbolicLink == true { return nil }
                count += 1
                let path = prefix.isEmpty ? name : prefix + "/" + name
                if values?.isDirectory == true {
                    return FileNode(path: path, name: name, isDirectory: true, children: list(url, prefix: path))
                }
                return FileNode(path: path, name: name, isDirectory: false, children: nil)
            }
            return nodes.sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        return list(folder, prefix: "")
    }
}
