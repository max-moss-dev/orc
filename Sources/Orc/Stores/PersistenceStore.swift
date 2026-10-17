import Foundation

struct PersistenceStore {
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init() {
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    var stateURL: URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0]
        return support
            .appendingPathComponent("OrcPM", isDirectory: true)
            .appendingPathComponent("state.json")
    }

    func load() -> PersistedState? {
        let url = stateURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }

        do {
            let data = try Data(contentsOf: url)
            return try decoder.decode(PersistedState.self, from: data)
        } catch {
            return nil
        }
    }

    func save(_ state: PersistedState) {
        let url = stateURL
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try encoder.encode(state)
            try data.write(to: url, options: [.atomic])
        } catch {
            NSLog("Failed to persist Orc state: \(error.localizedDescription)")
        }
    }
}
