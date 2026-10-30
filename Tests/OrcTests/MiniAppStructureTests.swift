import Foundation
import Testing
@testable import Orc

@Suite struct MiniAppStructureTests {
    @Test func libraryIsInstalledOnlyWhenReferenced() {
        #expect(MiniAppUILibrary.isReferenced(html: "<script src=\"vendor/orc-ui.js\"></script>", files: [:]))
        #expect(MiniAppUILibrary.isReferenced(html: "<html></html>", files: ["js/main.js": "// loads vendor/orc-ui.js"]))
        #expect(!MiniAppUILibrary.isReferenced(html: "<html></html>", files: [:]))
        #expect(MiniAppUILibrary.source.contains("window.OrcUI"))
    }

    @Test func folderTokenChangesOnEditAndDelete() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let sub = folder.appendingPathComponent("js", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "a".write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try "x".write(to: sub.appendingPathComponent("a.js"), atomically: true, encoding: .utf8)
        let first = AppStore.folderVersionToken(at: folder)
        #expect(first == AppStore.folderVersionToken(at: folder))
        try "xy".write(to: sub.appendingPathComponent("a.js"), atomically: true, encoding: .utf8)
        let second = AppStore.folderVersionToken(at: folder)
        #expect(first != second)
        try FileManager.default.removeItem(at: sub.appendingPathComponent("a.js"))
        #expect(second != AppStore.folderVersionToken(at: folder))
    }
}
