import Foundation

struct PersistenceStore {
    static let currentSchemaVersion = 1
    private static let backupInterval: TimeInterval = 600

    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    let stateURL: URL

    init(stateURL: URL? = nil) {
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        self.stateURL = stateURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OrcPM", isDirectory: true)
            .appendingPathComponent("state.json")
    }

    var backupURL: URL { stateURL.appendingPathExtension("bak") }

    /// Reads the state, falling back to the last backup. An unreadable file is moved aside, never overwritten,
    /// so a decoding problem cannot silently wipe the user's tasks and chat.
    func load() -> PersistedState? {
        let manager = FileManager.default
        guard manager.fileExists(atPath: stateURL.path) else { return nil }
        do {
            return try decode(stateURL)
        } catch {
            AppLog.error("state.json could not be read: \(error)")
            quarantine(stateURL)
        }
        if manager.fileExists(atPath: backupURL.path), let restored = try? decode(backupURL) {
            AppLog.info("Restored state from state.json.bak")
            return restored
        }
        return nil
    }

    func save(_ state: PersistedState) {
        var state = state
        state.schemaVersion = Self.currentSchemaVersion
        do {
            let manager = FileManager.default
            try manager.createDirectory(at: stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            refreshBackup()
            try encoder.encode(state).write(to: stateURL, options: [.atomic])
        } catch {
            AppLog.error("Failed to persist Orc state: \(error.localizedDescription)")
        }
    }

    private func decode(_ url: URL) throws -> PersistedState {
        let state = try decoder.decode(PersistedState.self, from: Data(contentsOf: url))
        if let version = state.schemaVersion, version > Self.currentSchemaVersion {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "State was written by a newer Orc (schema \(version))."])
        }
        return state
    }

    /// Copies the current good state to `.bak`, at most every ten minutes.
    private func refreshBackup() {
        let manager = FileManager.default
        guard manager.fileExists(atPath: stateURL.path), (try? decode(stateURL)) != nil else { return }
        if let attributes = try? manager.attributesOfItem(atPath: backupURL.path),
           let modified = attributes[.modificationDate] as? Date,
           Date().timeIntervalSince(modified) < Self.backupInterval { return }
        try? manager.removeItem(at: backupURL)
        try? manager.copyItem(at: stateURL, to: backupURL)
    }

    private func quarantine(_ url: URL) {
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let target = url.deletingLastPathComponent().appendingPathComponent("state.unreadable-\(stamp).json")
        try? FileManager.default.moveItem(at: url, to: target)
    }
}
