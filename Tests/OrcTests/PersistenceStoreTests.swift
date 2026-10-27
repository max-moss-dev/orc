import Foundation
import Testing
@testable import Orc

@Suite struct PersistenceStoreTests {
    let directory: URL
    let store: PersistenceStore

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("orc-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = PersistenceStore(stateURL: directory.appendingPathComponent("state.json"))
    }

    private func sampleState() -> PersistedState {
        PersistedState(schemaVersion: nil, tasks: [], messages: [], settings: AppSettings.defaults)
    }

    @Test func roundTripStampsSchemaVersion() throws {
        store.save(sampleState())
        let loaded = try #require(store.load())
        #expect(loaded.schemaVersion == PersistenceStore.currentSchemaVersion)
    }

    @Test func corruptFileIsMovedAsideNotOverwritten() throws {
        try Data("{ not json".utf8).write(to: store.stateURL)
        #expect(store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: store.stateURL.path))
        let kept = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(kept.contains { $0.hasPrefix("state.unreadable-") })
    }

    @Test func corruptFileFallsBackToBackup() throws {
        store.save(sampleState())
        try FileManager.default.copyItem(at: store.stateURL, to: store.backupURL)
        try Data("garbage".utf8).write(to: store.stateURL)
        #expect(store.load() != nil)
    }

    @Test func newerSchemaIsNotLoaded() throws {
        store.save(sampleState())
        var text = try String(contentsOf: store.stateURL, encoding: .utf8)
        text = text.replacingOccurrences(of: "\"schemaVersion\" : 1", with: "\"schemaVersion\" : 99")
        try text.write(to: store.stateURL, atomically: true, encoding: .utf8)
        #expect(store.load() == nil)
    }
}
