import Foundation
import Testing
@testable import Orc

@Suite struct LogStoreTests {
    private func makeStore(capacity: Int = 50, maxFileBytes: Int = 1_000_000) -> (LogStore, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("orc-log-\(UUID().uuidString).jsonl")
        return (LogStore(fileURL: url, capacity: capacity, maxFileBytes: maxFileBytes), url)
    }

    @Test func keepsOnlyTheNewestEntries() {
        let (store, url) = makeStore(capacity: 3)
        defer { try? FileManager.default.removeItem(at: url) }
        for i in 1...5 { store.record(.info, source: "host", "line \(i)") }
        #expect(store.entries().map(\.message) == ["line 3", "line 4", "line 5"])
    }

    @Test func filtersByAppLevelSourceAndText() {
        let (store, url) = makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        store.record(.info, source: "host", "started")
        store.record(.error, source: "page", app: "notes", "TypeError: x is undefined")
        store.record(.info, source: "page", app: "notes", "saved")
        store.record(.error, source: "backend", app: "music", "EADDRINUSE")
        #expect(store.entries(LogQuery(scope: .app("notes"))).count == 2)
        #expect(store.entries(LogQuery(scope: .host)).map(\.message) == ["started"])
        #expect(store.entries(LogQuery(minLevel: .error)).count == 2)
        #expect(store.entries(LogQuery(sources: ["backend"])).map(\.message) == ["EADDRINUSE"])
        #expect(store.entries(LogQuery(text: "typeerror")).count == 1)
        #expect(store.apps() == ["notes", "music"])
    }

    @Test func entriesSurviveARestart() {
        let (store, url) = makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        store.record(.warn, source: "web", app: "notes", "navigation failed")
        store.flush()
        let reopened = LogStore(fileURL: url, capacity: 50)
        let entry = reopened.entries().first
        #expect(entry?.message == "navigation failed" && entry?.level == .warn && entry?.app == "notes" && entry?.source == "web")
    }

    @Test func rotatesTheFileWhenItGrowsTooBig() throws {
        let (store, url) = makeStore(maxFileBytes: 600)
        let old = url.deletingPathExtension().appendingPathExtension("1.jsonl")
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: old) }
        for i in 1...12 { store.record(.info, source: "host", "a fairly long line of text number \(i) to fill the file") }
        store.flush()
        #expect(FileManager.default.fileExists(atPath: old.path))
        #expect(try Data(contentsOf: url).count <= 600)
    }

    @Test func masksSecretsAndCapsLength() {
        let (store, url) = makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        store.record(.info, source: "page", app: "a", "Authorization: Bearer abcdef1234567890 and api_key=hunter22 and sk-abcdefghijklmnopqrstuv")
        store.record(.info, source: "page", app: "a", String(repeating: "x", count: 9000))
        let all = store.entries()
        #expect(!all[0].message.contains("abcdef1234567890") && !all[0].message.contains("hunter22") && !all[0].message.contains("sk-abcdef"))
        #expect(all[0].message.contains("[redacted]"))
        #expect(all[1].message.count <= LogStore.maxMessageLength + 1)
    }

    @Test func clearEmptiesBufferAndFile() {
        let (store, url) = makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        store.record(.info, source: "host", "one")
        store.flush()
        store.clear()
        #expect(store.entries().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func logsToolAnswersWithMatchingLines() {
        let (store, url) = makeStore()
        defer { try? FileManager.default.removeItem(at: url) }
        store.record(.error, source: "page", app: "notes", "boom")
        store.record(.info, source: "page", app: "notes", "fine")
        store.record(.info, source: "host", "host line")
        let resolve: (String) -> String? = { $0.lowercased() == "notes" ? "notes" : nil }
        let errors = store.runTool(arguments: #"{"app":"Notes","level":"error"}"#, resolveApp: resolve, appName: { $0 })
        #expect(errors.ok && errors.text.contains("boom") && !errors.text.contains("fine"))
        let host = store.runTool(arguments: #"{"app":"orc"}"#, resolveApp: resolve, appName: { $0 })
        #expect(host.text.contains("host line") && !host.text.contains("boom"))
        let missing = store.runTool(arguments: #"{"app":"nope"}"#, resolveApp: resolve, appName: { $0 })
        #expect(!missing.ok && missing.text.contains("No app named nope"))
        let none = store.runTool(arguments: #"{"query":"zzz"}"#, resolveApp: resolve, appName: { $0 })
        #expect(none.ok && none.text == "No log lines match.")
    }

    @Test func chatExtractsTheLogsToolWithoutAnApp() {
        let reply = "Checking.\n```orc-tool\n{\"tool\":\"orc_logs\",\"args\":{\"level\":\"error\"}}\n```"
        let result = ChatToolCall.extract(from: reply, scopedApp: nil) { _ in nil }
        #expect(result?.call.appID == ChatToolCall.hostID)
        #expect(result?.call.arguments.contains("error") == true)
        #expect(result?.visibleText == "Checking.")
    }
}
