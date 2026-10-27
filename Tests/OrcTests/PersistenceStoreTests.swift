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

    @Test func oldStateKeepsClipboardHistoryAndNormalizesToThreeApps() throws {
        var settings = AppSettings.defaults
        let chatID = UUID(uuidString: "41D73278-E4C2-4690-901F-A96642DAE531")!
        settings.miniApps = [
            MiniAppDefinition(id: UUID(uuidString: "4F8F9B6A-7B4F-4D5D-9A54-0A07F54C8B34")!, kind: "clipboardHistory", name: "Clipboard History", source: .builtIn),
            MiniAppDefinition(id: UUID(uuidString: "9D037695-5537-49F9-96D9-351F7D3F17E9")!, kind: "activeApps", name: "Active Apps", source: .builtIn),
            MiniAppDefinition(id: UUID(uuidString: "2A0F70B8-53CB-4C20-A1B6-7990897E89C8")!, kind: "musicPlayer", name: "Music", source: .builtIn),
            MiniAppDefinition(id: UUID(uuidString: "C3D1E0A2-5B7F-4E8C-9F21-6A4D2B8E7C10")!, kind: "devices", name: "Devices", source: .builtIn),
            MiniAppDefinition(id: chatID, kind: "chat", name: "Chat", source: .builtIn),
            MiniAppDefinition(name: "Old prompt app", source: .runtime)
        ]
        store.save(PersistedState(schemaVersion: nil, tasks: [], messages: [], settings: settings))
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store.stateURL)) as? [String: Any])
        object["clipboardHistory"] = [["id": UUID().uuidString, "text": "hi", "copiedAt": "2026-01-01T00:00:00Z"]]
        object["musicTracks"] = [["id": UUID().uuidString, "title": "Song", "filePath": "/tmp/a.mp3"]]
        try JSONSerialization.data(withJSONObject: object).write(to: store.stateURL)
        let loaded = try #require(store.load())
        #expect(loaded.settings.miniApps?.count == 6)
        #expect(loaded.clipboardHistory?.map(\.text) == ["hi"])
        let apps = try #require(loaded.settings.normalized.miniApps)
        #expect(apps.map(\.kind) == ["chat", "clipboardHistory", "activeApps"])
        #expect(apps.first?.id == chatID)
    }

    @Test func clipboardHistoryRoundTrips() throws {
        var state = sampleState()
        state.clipboardHistory = [ClipboardHistoryItem(text: "one"), ClipboardHistoryItem(text: "two")]
        store.save(state)
        let loaded = try #require(store.load())
        #expect(loaded.clipboardHistory?.map(\.text) == ["one", "two"])
    }

    @Test func missingAppsAreRecreatedInOrder() throws {
        let apps = try #require(AppSettings.defaults.normalized.miniApps)
        #expect(apps.map(\.kind) == ["chat", "clipboardHistory", "activeApps"])
    }
}
