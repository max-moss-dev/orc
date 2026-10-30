import Foundation
import Testing
@testable import Orc

@Suite struct AppFileEditorTests {
    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orc-editor-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("src"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("node_modules/x"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "<h1>hi</h1>".write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try "console.log(1)".write(to: folder.appendingPathComponent("src/app.js"), atomically: true, encoding: .utf8)
        return folder
    }

    @Test func treeListsFoldersFirstAndSkipsNoise() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tree = AppFileEditor.tree(in: folder)
        #expect(tree.map(\.name) == ["src", "index.html"])
        #expect(tree[0].children?.map(\.path) == ["src/app.js"])
    }

    @Test func readsAndWritesInsideTheFolder() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try AppFileEditor.read("src/app.js", in: folder) == "console.log(1)")
        try AppFileEditor.write("console.log(2)", to: "src/app.js", in: folder)
        #expect(try AppFileEditor.read("src/app.js", in: folder) == "console.log(2)")
    }

    @Test func refusesPathsOutsideTheFolder() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: FileEditorError.self) { try AppFileEditor.read("../secret.txt", in: folder) }
        #expect(throws: FileEditorError.self) { try AppFileEditor.write("x", to: "/etc/hosts", in: folder) }
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("orc-outside-" + UUID().uuidString)
        try "secret".write(to: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.txt"), withDestinationURL: outside)
        #expect(throws: FileEditorError.self) { try AppFileEditor.read("link.txt", in: folder) }
    }

    @Test func refusesBinaryFiles() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data([0x89, 0x50, 0x00, 0x47]).write(to: folder.appendingPathComponent("logo.png"))
        #expect(throws: FileEditorError.self) { try AppFileEditor.read("logo.png", in: folder) }
    }
}
