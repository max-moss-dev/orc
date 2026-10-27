import Foundation
import Testing
@testable import Orc

@MainActor
@Suite struct AppTrashTests {
    let base: URL
    let apps: URL
    let trash: AppTrash

    init() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("orc-trash-" + UUID().uuidString)
        apps = base.appendingPathComponent("MiniApps", isDirectory: true)
        try FileManager.default.createDirectory(at: apps.appendingPathComponent("Web/demo"), withIntermediateDirectories: true)
        try Data("<h1>hi</h1>".utf8).write(to: apps.appendingPathComponent("Web/demo/index.html"))
        trash = AppTrash(trashRoot: base.appendingPathComponent("Trash"), miniAppsRoot: apps)
    }

    @Test func moveThenRestoreBringsFilesBack() throws {
        let entry = try #require(trash.move(name: "Demo", paths: [apps.appendingPathComponent("Web/demo")]))
        #expect(!FileManager.default.fileExists(atPath: apps.appendingPathComponent("Web/demo").path))
        #expect(trash.entries.count == 1)
        #expect(entry.sizeBytes > 0)
        try trash.restore(entry)
        #expect(FileManager.default.fileExists(atPath: apps.appendingPathComponent("Web/demo/index.html").path))
        #expect(trash.entries.isEmpty)
    }

    @Test func restoreRefusesToOverwriteANewerApp() throws {
        let entry = try #require(trash.move(name: "Demo", paths: [apps.appendingPathComponent("Web/demo")]))
        try FileManager.default.createDirectory(at: apps.appendingPathComponent("Web/demo"), withIntermediateDirectories: true)
        #expect(throws: AppTrashError.self) { try trash.restore(entry) }
        #expect(trash.entries.count == 1)
    }

    @Test func pathsOutsideTheAppsFolderAreIgnored() throws {
        let outside = base.appendingPathComponent("secret.txt")
        try Data("x".utf8).write(to: outside)
        #expect(trash.move(name: "Nope", paths: [outside]) == nil)
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }

    @Test func expiredEntriesArePurgedAndEmptyClearsTheRest() throws {
        trash.move(name: "Demo", paths: [apps.appendingPathComponent("Web/demo")])
        trash.purgeExpired(now: Date().addingTimeInterval(31 * 86_400))
        #expect(trash.entries.isEmpty)
        try FileManager.default.createDirectory(at: apps.appendingPathComponent("Web/two"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: apps.appendingPathComponent("Web/two/a.txt"))
        trash.move(name: "Two", paths: [apps.appendingPathComponent("Web/two")])
        trash.empty()
        #expect(trash.entries.isEmpty)
    }
}
