import Foundation

/// An app (or leftover data) removed from Orc and kept until restored, deleted for good, or expired.
struct TrashedApp: Codable, Identifiable, Equatable {
    struct Item: Codable, Equatable {
        /// Original location relative to the mini apps folder.
        var relativePath: String
        /// File or folder name inside the entry's `items` directory.
        var stored: String
    }

    var id: String
    var name: String
    var icon: String
    var runtimeID: String?
    var deletedAt: Date
    var items: [Item]
    var sizeBytes: Int64
}

enum AppTrashError: LocalizedError {
    case occupied(String)
    case missing

    var errorDescription: String? {
        switch self {
        case .occupied(let name): "“\(name)” already exists. Remove or rename it before restoring."
        case .missing: "This item is no longer in the trash."
        }
    }
}

/// Orc's own trash for apps, so Settings can list, restore and empty it. Lives next to the mini apps folder.
@MainActor
final class AppTrash: ObservableObject {
    static let retentionDays = 30
    static let shared = AppTrash(
        trashRoot: PersistenceStore().stateURL.deletingLastPathComponent().appendingPathComponent("Trash", isDirectory: true),
        miniAppsRoot: PersistenceStore().stateURL.deletingLastPathComponent().appendingPathComponent("MiniApps", isDirectory: true)
    )

    @Published private(set) var entries: [TrashedApp] = []
    let trashRoot: URL
    let miniAppsRoot: URL
    private let manager = FileManager.default

    init(trashRoot: URL, miniAppsRoot: URL) {
        self.trashRoot = trashRoot
        self.miniAppsRoot = miniAppsRoot
        reload()
    }

    var totalBytes: Int64 { entries.reduce(0) { $0 + $1.sizeBytes } }

    func reload() {
        let folders = (try? manager.contentsOfDirectory(at: trashRoot, includingPropertiesForKeys: nil)) ?? []
        let decoder = Self.decoder
        entries = folders.compactMap { folder in
            (try? Data(contentsOf: folder.appendingPathComponent("entry.json"))).flatMap { try? decoder.decode(TrashedApp.self, from: $0) }
        }.sorted { $0.deletedAt > $1.deletedAt }
    }

    /// Moves the given files (all under the mini apps folder) into one trash entry. Returns nil when none exist.
    @discardableResult
    func move(name: String, icon: String = "app.dashed", runtimeID: String? = nil, paths: [URL]) -> TrashedApp? {
        let root = miniAppsRoot.resolvingSymlinksInPath().path + "/"
        let sources = paths.filter { manager.fileExists(atPath: $0.path) && $0.resolvingSymlinksInPath().path.hasPrefix(root) }
        guard !sources.isEmpty else { return nil }
        let id = UUID().uuidString
        let folder = trashRoot.appendingPathComponent(id, isDirectory: true)
        let itemsFolder = folder.appendingPathComponent("items", isDirectory: true)
        do { try manager.createDirectory(at: itemsFolder, withIntermediateDirectories: true) }
        catch { AppLog.error("Trash: cannot create \(folder.path): \(error)"); return nil }
        var items: [TrashedApp.Item] = []
        var size: Int64 = 0
        for (index, source) in sources.enumerated() {
            let stored = String(index)
            let relative = String(source.resolvingSymlinksInPath().path.dropFirst(root.count))
            size += Self.size(of: source)
            do {
                try manager.moveItem(at: source, to: itemsFolder.appendingPathComponent(stored))
                items.append(.init(relativePath: relative, stored: stored))
            } catch { AppLog.error("Trash: cannot move \(source.path): \(error)") }
        }
        guard !items.isEmpty else { try? manager.removeItem(at: folder); return nil }
        let entry = TrashedApp(id: id, name: name, icon: icon, runtimeID: runtimeID, deletedAt: Date(), items: items, sizeBytes: size)
        do { try Self.encoder.encode(entry).write(to: folder.appendingPathComponent("entry.json"), options: .atomic) }
        catch { AppLog.error("Trash: cannot write entry for \(name): \(error)") }
        reload()
        return entry
    }

    func restore(_ entry: TrashedApp) throws {
        let folder = trashRoot.appendingPathComponent(entry.id, isDirectory: true)
        guard manager.fileExists(atPath: folder.path) else { throw AppTrashError.missing }
        // Check every destination first so a conflict leaves the entry untouched.
        for item in entry.items {
            let destination = miniAppsRoot.appendingPathComponent(item.relativePath)
            if manager.fileExists(atPath: destination.path) { throw AppTrashError.occupied(destination.lastPathComponent) }
        }
        for item in entry.items {
            let destination = miniAppsRoot.appendingPathComponent(item.relativePath)
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.moveItem(at: folder.appendingPathComponent("items/" + item.stored), to: destination)
        }
        try? manager.removeItem(at: folder)
        reload()
    }

    func delete(_ entry: TrashedApp) {
        try? manager.removeItem(at: trashRoot.appendingPathComponent(entry.id, isDirectory: true))
        reload()
    }

    func empty() {
        for entry in entries { try? manager.removeItem(at: trashRoot.appendingPathComponent(entry.id, isDirectory: true)) }
        reload()
    }

    func purgeExpired(now: Date = Date()) {
        let limit = now.addingTimeInterval(-Double(Self.retentionDays) * 86_400)
        let expired = entries.filter { $0.deletedAt < limit }
        for entry in expired { try? manager.removeItem(at: trashRoot.appendingPathComponent(entry.id, isDirectory: true)) }
        if !expired.isEmpty { reload() }
    }

    func daysLeft(_ entry: TrashedApp, now: Date = Date()) -> Int {
        let remaining = entry.deletedAt.addingTimeInterval(Double(Self.retentionDays) * 86_400).timeIntervalSince(now)
        return max(0, Int((remaining / 86_400).rounded(.up)))
    }

    private static func size(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        var total: Int64 = 0
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys)
        for case let file as URL in enumerator ?? FileManager.DirectoryEnumerator() {
            let values = try? file.resourceValues(forKeys: Set(keys))
            if values?.isRegularFile == true { total += Int64(values?.totalFileAllocatedSize ?? 0) }
        }
        if total == 0, let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true {
            total = Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
