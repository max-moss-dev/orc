import Foundation
import Testing
@testable import Orc

@Suite struct AppVersionDeleteTests {
    private func makeRepo() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orc-delete-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try AppVersionControl.git(["init", "-b", "main"], in: folder)
        _ = try AppVersionControl.git(["config", "user.name", "T"], in: folder)
        _ = try AppVersionControl.git(["config", "user.email", "t@example.com"], in: folder)
        return folder
    }

    private func commit(_ file: String, _ text: String, in folder: URL) throws -> String {
        try text.write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
        _ = try AppVersionControl.git(["add", "-A"], in: folder)
        _ = try AppVersionControl.git(["commit", "-m", "add \(file)"], in: folder)
        return try AppVersionControl.git(["rev-parse", "HEAD"], in: folder)
    }

    @Test func deletingAMiddleVersionKeepsTheOthers() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try commit("a.txt", "a\n", in: folder)
        let middle = try commit("b.txt", "b\n", in: folder)
        _ = try commit("c.txt", "c\n", in: folder)
        try AppVersionControl.deleteVersion(in: folder, sha: middle)
        #expect(try AppVersionControl.git(["rev-list", "--count", "HEAD"], in: folder) == "2")
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("b.txt").path))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("c.txt").path))
    }

    @Test func deletingAVersionKeepsALaterOneThatBecomesEmpty() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try commit("a.txt", "a\n", in: folder)
        _ = try commit("b.txt", "two\n", in: folder)
        _ = try commit("b.txt", "three\n", in: folder)
        // "Restore v2" then "Restore v3": once the first restore is gone, the second changes nothing, but it is still a version.
        let restoreTwo = try commit("b.txt", "two\n", in: folder)
        _ = try commit("b.txt", "three\n", in: folder)
        try AppVersionControl.deleteVersion(in: folder, sha: restoreTwo)
        #expect(try AppVersionControl.git(["rev-list", "--count", "HEAD"], in: folder) == "4")
        #expect(try String(contentsOf: folder.appendingPathComponent("b.txt"), encoding: .utf8) == "three\n")
    }

    @Test func undoPutsTheDeletedVersionBack() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try commit("a.txt", "a\n", in: folder)
        let middle = try commit("b.txt", "b\n", in: folder)
        let head = try commit("c.txt", "c\n", in: folder)
        let backup = try AppVersionControl.deleteVersion(in: folder, sha: middle)
        let deleted = DeletedVersion(number: 2, subject: "add b.txt", backupSHA: backup.sha, headSHA: backup.head, backupRef: backup.ref)
        try AppVersionControl.undoDelete(in: folder, deleted: deleted)
        #expect(try AppVersionControl.git(["rev-parse", "HEAD"], in: folder) == head)
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("b.txt").path))
    }

    @Test func firstVersionAndDirtyTreeAreRefused() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try commit("a.txt", "a\n", in: folder)
        let second = try commit("b.txt", "b\n", in: folder)
        #expect(throws: GitFailure.self) { try AppVersionControl.deleteVersion(in: folder, sha: first) }
        try "x\n".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        #expect(throws: GitFailure.self) { try AppVersionControl.deleteVersion(in: folder, sha: second) }
    }

    @Test func conflictingDeleteLeavesHistoryUntouched() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try commit("a.txt", "one\n", in: folder)
        let middle = try commit("a.txt", "two\n", in: folder)
        let head = try commit("a.txt", "three\n", in: folder)
        #expect(throws: GitFailure.self) { try AppVersionControl.deleteVersion(in: folder, sha: middle) }
        #expect(try AppVersionControl.git(["rev-parse", "HEAD"], in: folder) == head)
        #expect(try AppVersionControl.git(["status", "--porcelain"], in: folder).isEmpty)
    }

    @Test func diffTextShowsHunksAndNewFiles() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try commit("a.txt", "old\n", in: folder)
        try "new\n".write(to: folder.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "fresh\n".write(to: folder.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        let modified = AppVersionControl.diffText(for: AppFileChange(status: "modified", path: "a.txt"), in: folder)
        #expect(modified.hasPrefix("@@") && modified.contains("-old") && modified.contains("+new"))
        let added = AppVersionControl.diffText(for: AppFileChange(status: "new", path: "b.txt"), in: folder)
        #expect(added.contains("+fresh"))
    }

    @Test func diffRowsCarryLineNumbers() {
        let rows = DiffRow.parse("@@ -7,3 +7,3 @@\n keep\n-old\n+new\n tail\n")
        #expect(rows.map(\.kind) == [.hunk, .context, .removed, .added, .context])
        #expect(rows[1].old == 7 && rows[1].new == 7)
        #expect(rows[2].old == 8 && rows[2].new == nil)
        #expect(rows[3].old == nil && rows[3].new == 8)
        #expect(rows[4].old == 9 && rows[4].new == 9)
    }

    @Test func renamingAMiddleVersionKeepsFilesAndOtherMessages() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try commit("a.txt", "a\n", in: folder)
        let middle = try commit("b.txt", "b\n", in: folder)
        _ = try commit("c.txt", "c\n", in: folder)
        let treeBefore = try AppVersionControl.git(["rev-parse", "HEAD^{tree}"], in: folder)
        let authorDate = try AppVersionControl.git(["log", "-1", "--format=%aI", middle], in: folder)
        try AppVersionControl.renameVersion(in: folder, sha: middle, message: "Add the b file")
        #expect(try AppVersionControl.git(["log", "--format=%s"], in: folder) == "add c.txt\nAdd the b file\nadd a.txt")
        #expect(try AppVersionControl.git(["rev-parse", "HEAD^{tree}"], in: folder) == treeBefore)
        #expect(try AppVersionControl.git(["log", "-1", "--format=%aI", "HEAD~1"], in: folder) == authorDate)
        #expect(try AppVersionControl.git(["status", "--porcelain"], in: folder).isEmpty)
    }

    @Test func renamingTheFirstAndLastVersionWorks() throws {
        let folder = try makeRepo()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try commit("a.txt", "a\n", in: folder)
        _ = try commit("b.txt", "b\n", in: folder)
        let last = try AppVersionControl.git(["rev-parse", "HEAD"], in: folder)
        try AppVersionControl.renameVersion(in: folder, sha: first, message: "Start")
        let newLast = try AppVersionControl.git(["rev-parse", "HEAD"], in: folder)
        try AppVersionControl.renameVersion(in: folder, sha: newLast, message: "Finish")
        #expect(last != newLast)
        #expect(try AppVersionControl.git(["log", "--format=%s"], in: folder) == "Finish\nStart")
    }
}
