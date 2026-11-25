import Foundation
import Testing
@testable import Orc

struct AppSandboxProfileTests {
    @Test func quotesEscapeBackslashAndQuote() {
        #expect(AppSandbox.quote("/a\"b\\c") == "\"/a\\\"b\\\\c\"")
        #expect(AppSandbox.quote("a\nb") == "\"a\\nb\"")
    }

    @Test func installPrefixIsFolderAboveBin() {
        #expect(AppSandbox.installPrefix(of: "/Users/x/.nvm/versions/node/v22.1.0/bin/node") == "/Users/x/.nvm/versions/node/v22.1.0")
        #expect(AppSandbox.installPrefix(of: "/Users/x/tools/runner") == "/Users/x/tools")
    }

    @Test func denyComesBeforeReallowAndWriteDenyBeforeWriteAllow() {
        let text = AppSandbox.profile(home: "/Users/x", readOnly: ["/Users/x/app"], readWrite: ["/Users/x/data"])
        let lines = text.split(separator: "\n").map(String.init)
        func index(_ needle: String) -> Int { lines.firstIndex { $0.contains(needle) } ?? -1 }
        #expect(lines.first == "(version 1)")
        #expect(index("(allow default)") < index("(deny file-read* (subpath \"/Users/x\"))"))
        #expect(index("(deny file-read*") < index("(allow file-read* (subpath \"/Users/x/app\"))"))
        #expect(index("(deny file-read*") < index("(allow file-read* (subpath \"/Users/x/data\"))"))
        #expect(index("(deny file-write*") < index("(allow file-write* (subpath \"/Users/x/data\"))"))
        #expect(index("(deny file-write*") < index("(allow file-write* (subpath \"/private/tmp\"))"))
        #expect(!text.contains("(allow file-write* (subpath \"/Users/x/app\"))"))
    }

    @Test func pathsWithQuotesAreEscapedInProfile() {
        let text = AppSandbox.profile(home: "/Users/x", readOnly: ["/Users/x/we\"ird"], readWrite: [])
        #expect(text.contains("(subpath \"/Users/x/we\\\"ird\")"))
    }

    @Test func wrapPrependsSandboxExec() {
        let wrapped = AppSandbox.wrap(executable: "/bin/echo", arguments: ["hi"], profile: "P")
        #expect(wrapped.executable == "/usr/bin/sandbox-exec")
        #expect(wrapped.arguments == ["-p", "P", "/bin/echo", "hi"])
    }

    @Test func canonicalResolvesTempSymlinkEvenForMissingPaths() {
        #expect(AppSandbox.canonical("/var/folders/zz-missing/x") == "/private/var/folders/zz-missing/x")
    }
}

struct AppSandboxIntegrationTests {
    private func run(_ profile: String, _ executable: String, _ arguments: [String], cwd: String) throws -> Int32 {
        let process = Process()
        let wrapped = AppSandbox.wrap(executable: executable, arguments: arguments, profile: profile)
        process.executableURL = URL(fileURLWithPath: wrapped.executable)
        process.arguments = wrapped.arguments
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    @Test func sandboxLimitsReadsAndWrites() throws {
        guard AppSandbox.isAvailable else { return }
        let home = NSHomeDirectory()
        let root = URL(fileURLWithPath: home).appendingPathComponent(".orc-sandbox-test-\(UUID().uuidString)")
        let app = root.appendingPathComponent("app"), data = root.appendingPathComponent("data")
        let outside = root.appendingPathComponent("outside")
        let fm = FileManager.default
        for dir in [app, data, outside] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: root) }
        try "a".write(to: app.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "s".write(to: outside.appendingPathComponent("s.txt"), atomically: true, encoding: .utf8)

        let profile = AppSandbox.backendProfile(home: home, appFolder: app.path, dataFolder: data.path, executable: "/bin/cat")
        let cwd = app.path
        #expect(try run(profile, "/bin/cat", [app.appendingPathComponent("a.txt").path], cwd: cwd) == 0)
        #expect(try run(profile, "/bin/cat", [outside.appendingPathComponent("s.txt").path], cwd: cwd) != 0)
        #expect(try run(profile, "/bin/sh", ["-c", "echo x > '\(app.path)/w.txt'"], cwd: cwd) != 0)
        #expect(try run(profile, "/bin/sh", ["-c", "echo x > '\(outside.path)/w.txt'"], cwd: cwd) != 0)
        #expect(try run(profile, "/bin/sh", ["-c", "echo x > '\(data.path)/w.txt'"], cwd: cwd) == 0)
        #expect(fm.fileExists(atPath: data.appendingPathComponent("w.txt").path))
        #expect(!fm.fileExists(atPath: app.appendingPathComponent("w.txt").path))
        #expect(try run(profile, "/bin/sh", ["-c", "t=$(mktemp) && rm \"$t\""], cwd: cwd) == 0)
    }

    @Test func extraReadableFoldersAreReadOnly() throws {
        guard AppSandbox.isAvailable else { return }
        let home = NSHomeDirectory()
        let root = URL(fileURLWithPath: home).appendingPathComponent(".orc-sandbox-test-\(UUID().uuidString)")
        let app = root.appendingPathComponent("app"), data = root.appendingPathComponent("data")
        let logs = root.appendingPathComponent("logs"), secret = root.appendingPathComponent("secret")
        let fm = FileManager.default
        for dir in [app, data, logs, secret] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: root) }
        try "l".write(to: logs.appendingPathComponent("s.jsonl"), atomically: true, encoding: .utf8)
        try "s".write(to: secret.appendingPathComponent("auth.json"), atomically: true, encoding: .utf8)

        let profile = AppSandbox.backendProfile(home: home, appFolder: app.path, dataFolder: data.path, executable: "/bin/cat",
                                                extraReadable: [logs.path])
        #expect(try run(profile, "/bin/cat", [logs.appendingPathComponent("s.jsonl").path], cwd: app.path) == 0)
        #expect(try run(profile, "/bin/cat", [secret.appendingPathComponent("auth.json").path], cwd: app.path) != 0)
        #expect(try run(profile, "/bin/sh", ["-c", "echo x > '\(logs.path)/w.txt'"], cwd: app.path) != 0)
    }

    @Test func agentSessionFoldersStayOutOfCredentials() {
        let folders = AppSandbox.agentSessionFolders(home: "/Users/x")
        #expect(folders == ["/Users/x/.claude/projects", "/Users/x/.codex/sessions"])
        #expect(!folders.contains("/Users/x/.claude") && !folders.contains("/Users/x/.codex"))
    }
}

struct AppSandboxRuntimeRootTests {
    @Test func systemExecutablesAddNoRoot() {
        #expect(AppSandbox.runtimeRoots(forExecutable: "/usr/bin/python3", home: NSHomeDirectory()).isEmpty)
    }

    @Test func homeInstallsGetTheirPrefix() {
        let home = NSHomeDirectory()
        let roots = AppSandbox.runtimeRoots(forExecutable: home + "/.bun/bin/bun", home: home)
        #expect(roots.contains(AppSandbox.canonical(home + "/.bun")))
    }
}
