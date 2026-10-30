import Foundation
import Testing
@testable import Orc

@Suite struct AppDiscardTests {
    private func makeRepo() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orc-discard-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try AppVersionControl.git(["init", "-b", "main"], in: folder)
        _ = try AppVersionControl.git(["config", "user.name", "T"], in: folder)
        _ = try AppVersionControl.git(["config", "user.email", "t@example.com"], in: folder)
        try write("hello\n", "index.html", in: folder)
        try write("keep\n", "my file é.txt", in: folder)
        try write("gone\n", "old.js", in: folder)
        _ = try AppVersionControl.git(["add", "-A"], in: folder)
        _ = try AppVersionControl.git(["commit", "-m", "base"], in: folder)
        return folder
    }

    private func write(_ text: String, _ name: String, in folder: URL) throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func read(_ name: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    private func status(_ folder: URL) throws -> [String] {
        try AppVersionControl.git(["status", "--porcelain", "-z", "--no-renames", "-uall"], in: folder, trimmed: false)
            .split(separator: "\0").map { String($0.dropFirst(3)) }.sorted()
    }

    @Test func discardAllThenUndoRestoresEverything() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("changed\n", "index.html", in: folder)
        try write("new\n", "added.css", in: folder)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("old.js"))

        try AppVersionControl.discardChanges(in: folder, paths: nil)
        #expect(try status(folder).isEmpty)
        #expect(read("index.html", in: folder) == "hello\n")
        #expect(read("old.js", in: folder) == "gone\n")
        #expect(read("added.css", in: folder) == nil)
        #expect(AppVersionControl.discardStashes(in: folder).count == 1)

        try AppVersionControl.restoreNewestDiscard(in: folder)
        #expect(read("index.html", in: folder) == "changed\n")
        #expect(read("added.css", in: folder) == "new\n")
        #expect(read("old.js", in: folder) == nil)
        #expect(AppVersionControl.discardStashes(in: folder).isEmpty)
    }

    @Test func discardOneTrackedFileLeavesTheRest() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("changed\n", "index.html", in: folder)
        try write("other\n", "my file é.txt", in: folder)
        try AppVersionControl.discardChanges(in: folder, paths: ["my file é.txt"])
        #expect(read("my file é.txt", in: folder) == "keep\n")
        #expect(read("index.html", in: folder) == "changed\n")
        #expect(try status(folder) == ["index.html"])
        try AppVersionControl.restoreNewestDiscard(in: folder)
        #expect(read("my file é.txt", in: folder) == "other\n")
    }

    @Test func discardOneUntrackedFile() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub dir"), withIntermediateDirectories: true)
        try write("a\n", "sub dir/new [1].txt", in: folder)
        try write("b\n", "other.txt", in: folder)
        try AppVersionControl.discardChanges(in: folder, paths: ["sub dir/new [1].txt"])
        #expect(read("sub dir/new [1].txt", in: folder) == nil)
        #expect(read("other.txt", in: folder) == "b\n")
        try AppVersionControl.restoreNewestDiscard(in: folder)
        #expect(read("sub dir/new [1].txt", in: folder) == "a\n")
    }

    @Test func discardOneDeletedFile() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.removeItem(at: folder.appendingPathComponent("old.js"))
        try AppVersionControl.discardChanges(in: folder, paths: ["old.js"])
        #expect(read("old.js", in: folder) == "gone\n")
        try AppVersionControl.restoreNewestDiscard(in: folder)
        #expect(read("old.js", in: folder) == nil)
    }

    @Test func discardWithNothingToDiscardFails() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: GitFailure.self) { try AppVersionControl.discardChanges(in: folder, paths: nil) }
        #expect(AppVersionControl.discardStashes(in: folder).isEmpty)
    }

    @Test func undoRefusesWhenAStashedFileChangedAgain() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("discarded\n", "index.html", in: folder)
        try AppVersionControl.discardChanges(in: folder, paths: nil)
        try write("newer work\n", "index.html", in: folder)
        do {
            try AppVersionControl.restoreNewestDiscard(in: folder)
            Issue.record("undo should have been refused")
        } catch {
            #expect(error.localizedDescription.contains("index.html changed since"))
        }
        #expect(read("index.html", in: folder) == "newer work\n")
        #expect(AppVersionControl.discardStashes(in: folder).count == 1)
    }

    @Test func undoKeepsTheStashOnAConflict() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("discarded\n", "index.html", in: folder)
        try AppVersionControl.discardChanges(in: folder, paths: nil)
        try write("committed meanwhile\n", "index.html", in: folder)
        try AppVersionControl.commitScanned(in: folder, message: "other change")
        do {
            try AppVersionControl.restoreNewestDiscard(in: folder)
            Issue.record("undo should have conflicted")
        } catch {
            #expect(error.localizedDescription.contains("kept in the stash"))
        }
        #expect(AppVersionControl.discardStashes(in: folder).count == 1)
    }

    @Test func undoPicksTheNewestOrcStashNotTheTopOne() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("first\n", "index.html", in: folder)
        try AppVersionControl.discardChanges(in: folder, paths: nil)
        try write("mine\n", "old.js", in: folder)
        _ = try AppVersionControl.git(["stash", "push", "-m", "someone else's stash"], in: folder)
        #expect(try AppVersionControl.git(["stash", "list"], in: folder).hasPrefix("stash@{0}: On main: someone"))
        try AppVersionControl.restoreNewestDiscard(in: folder)
        #expect(read("index.html", in: folder) == "first\n")
        #expect(read("old.js", in: folder) == "gone\n")
        #expect(try AppVersionControl.git(["stash", "list"], in: folder).contains("someone else's stash"))
    }

    @Test func oldDiscardStashesArePruned() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("x\n", "index.html", in: folder)
        try AppVersionControl.discardChanges(in: folder, paths: nil)
        AppVersionControl.pruneDiscardStashes(in: folder, now: Date())
        #expect(AppVersionControl.discardStashes(in: folder).count == 1)
        AppVersionControl.pruneDiscardStashes(in: folder, now: Date().addingTimeInterval(31 * 24 * 3600))
        #expect(AppVersionControl.discardStashes(in: folder).isEmpty)
    }

    @Test func stagedChangesGoToTheModelOnlyAfterTheSecretScan() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write("body { color: red }\n", "style.css", in: folder)
        let changes = try AppVersionControl.stagedChanges(in: folder)
        #expect(changes.stat.contains("style.css"))
        #expect(changes.diff.contains("+body { color: red }"))
        #expect(changes.subjects == ["base"])
        try write("t = \"ghp_" + String(repeating: "a1B2", count: 9) + "\"\n", "app.js", in: folder)
        #expect(throws: GitFailure.self) { try AppVersionControl.stagedChanges(in: folder) }
        #expect(try AppVersionControl.git(["diff", "--cached", "--name-only"], in: folder).isEmpty)
    }
}

@Suite struct AppRestoreVersionTests {
    private func git(_ arguments: [String], _ folder: URL) throws -> String { try AppVersionControl.git(arguments, in: folder) }

    @Test func restoringAnOldVersionAddsANewVersionWithItsFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orc-restore-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try git(["init", "-b", "main"], folder)
        _ = try git(["config", "user.name", "T"], folder)
        _ = try git(["config", "user.email", "t@example.com"], folder)
        try "one\n".write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        _ = try git(["add", "-A"], folder); _ = try git(["commit", "-m", "v1"], folder)
        let first = try git(["rev-parse", "HEAD"], folder)
        try "two\n".write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        try "x\n".write(to: folder.appendingPathComponent("added.js"), atomically: true, encoding: .utf8)
        _ = try git(["add", "-A"], folder); _ = try git(["commit", "-m", "v2"], folder)

        try AppVersionControl.restoreVersion(in: folder, sha: first, message: "Restore v1: v1")
        #expect(try String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8) == "one\n")
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("added.js").path))
        #expect(try git(["rev-list", "--count", "HEAD"], folder) == "3")
        #expect(try git(["log", "-1", "--format=%s"], folder) == "Restore v1: v1")
        #expect(try git(["status", "--porcelain"], folder).isEmpty)
    }

    @Test func restoreRefusesWithUnsavedChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orc-restore-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try git(["init", "-b", "main"], folder)
        _ = try git(["config", "user.name", "T"], folder)
        _ = try git(["config", "user.email", "t@example.com"], folder)
        try "one\n".write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        _ = try git(["add", "-A"], folder); _ = try git(["commit", "-m", "v1"], folder)
        let first = try git(["rev-parse", "HEAD"], folder)
        try "edited\n".write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        #expect(throws: GitFailure.self) { try AppVersionControl.restoreVersion(in: folder, sha: first, message: "x") }
        #expect(try String(contentsOf: folder.appendingPathComponent("index.html"), encoding: .utf8) == "edited\n")
    }
}
