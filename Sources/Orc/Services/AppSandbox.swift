import Foundation

/// Filesystem sandboxing through macOS `sandbox-exec` (SBPL).
///
/// SBPL evaluates rules in order and the LAST matching rule wins for an operation, so every profile is built as
/// `(allow default)`, a broad deny, then narrower re-allows. Network and everything else stays allowed.
enum AppSandbox {
    static let executablePath = "/usr/bin/sandbox-exec"

    static var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: executablePath) }

    /// Writable everywhere a process legitimately needs scratch space and devices (never the home folder).
    static let tempWritePaths = ["/private/tmp", "/private/var/folders", "/private/var/tmp", "/dev"]

    /// Builds the profile.
    /// - home: folder whose contents are unreadable unless re-allowed.
    /// - readOnly: subpaths inside (or outside) home that may be read.
    /// - readWrite: subpaths that may be read and written.
    /// - writeOnly: extra subpaths that may be written (temp dirs are always added).
    /// - readFiles: single files that may be read.
    /// - readWritePrefixes: files that may be read and written, matched by name prefix (`~/.claude.json` and its `.tmp` and `.backup` siblings).
    static func profile(home: String, readOnly: [String], readWrite: [String], extraWritable: [String] = [],
                        readFiles: [String] = [], readWritePrefixes: [String] = []) -> String {
        let home = canonical(home)
        // A symlinked CLI (`~/.local/bin/claude`) is opened by its own path before it resolves, so both spellings are allowed.
        let files = unique(readFiles + readFiles.map(canonical))
        let prefixes = unique(readWritePrefixes.map(canonical))
        let reads = unique(readOnly.map(canonical) + readWrite.map(canonical))
        let writes = unique(readWrite.map(canonical) + extraWritable.map(canonical) + tempWritePaths)
        // Runtimes lstat every ancestor of a path while resolving it, so those folders (and only those) stay stat-able.
        let ancestors = unique(([home] + (reads + files + prefixes).flatMap { ancestorFolders(of: $0, below: home) }))
        var lines = [
            "(version 1)",
            "(allow default)",
            "(deny file-read* (subpath \(quote(home))))",
            "(allow file-read-metadata" + ancestors.map { " (literal \(quote($0)))" }.joined() + ")",
        ]
        for path in reads { lines.append("(allow file-read* (subpath \(quote(path))))") }
        for path in files { lines.append("(allow file-read* (literal \(quote(path))))") }
        for path in prefixes { lines.append("(allow file-read* (prefix \(quote(path))))") }
        lines.append("(deny file-write* (subpath \"/\"))")
        for path in writes { lines.append("(allow file-write* (subpath \(quote(path))))") }
        for path in prefixes { lines.append("(allow file-write* (prefix \(quote(path))))") }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Profile for a mini app backend: reads its folder, data folder and runtime tree; writes only the data folder.
    /// `extraReadable` adds folders a permission opens read only (`agentSessionFolders` for `agentSessionsRead`).
    static func backendProfile(home: String = NSHomeDirectory(), appFolder: String, dataFolder: String, executable: String,
                               extraReadable: [String] = []) -> String {
        profile(home: home, readOnly: [appFolder] + runtimeRoots(forExecutable: executable, home: home) + extraReadable,
                readWrite: [dataFolder])
    }

    /// Session logs of coding agents (Claude Code transcripts, Codex sessions), readable by a backend with
    /// `agentSessionsRead`. Only these folders: never `~/.claude` itself (credentials, settings) or `~/.codex/auth.json`.
    static func agentSessionFolders(home: String = NSHomeDirectory()) -> [String] {
        [home + "/.claude/projects", home + "/.codex/sessions"]
    }

    /// Profile for a Codex chat reply: reads the working tree, the CLI install, `~/.codex` and the shared skills folder
    /// `~/.agents/skills` (Codex walks it on start; a denied folder logs an error even when it does not exist); writes only
    /// `~/.codex` and temp.
    /// `extraReadable` covers attached files outside the working tree; `workingDirectoryWritable` is only for a user-chosen workspace-write chat.
    static func codexChatProfile(home: String = NSHomeDirectory(), workingDirectory: String, executable: String,
                                 extraReadable: [String] = [], workingDirectoryWritable: Bool = false) -> String {
        let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.codex"
        return profile(home: home,
                       readOnly: [workingDirectory] + extraReadable + runtimeRoots(forExecutable: executable, home: home) + [home + "/.agents/skills"],
                       readWrite: [codexHome] + (workingDirectoryWritable ? [workingDirectory] : []))
    }

    /// Profile for a Claude Code chat reply: reads the working tree and the CLI install, reads and writes its own config, state and cache,
    /// and reads the login keychain file (the credential itself comes from the Keychain service). The rest of the home folder is denied.
    static func claudeChatProfile(home: String = NSHomeDirectory(), workingDirectory: String, executable: String,
                                  extraReadable: [String] = []) -> String {
        let home = canonical(home)
        // `~/.local/bin/claude` links into `~/.local/share/claude`; `~/.local` itself also holds other tools' data and stays closed.
        let runtime = runtimeRoots(forExecutable: executable, home: home).filter { $0 != home + "/.local" }
        return profile(home: home,
                       readOnly: [workingDirectory] + extraReadable + runtime + [home + "/.local/share/claude"],
                       readWrite: [home + "/.claude", home + "/.local/state/claude", home + "/Library/Caches/claude-cli-nodejs"],
                       readFiles: [executable, home + "/Library/Keychains/login.keychain-db"],
                       readWritePrefixes: [home + "/.claude.json"])
    }

    /// Profile for an Antigravity chat reply: reads the working tree and the CLI, reads and writes `~/.gemini` (its login, settings,
    /// conversations and the helpers it updates itself), and reads the login keychain file. The rest of the home folder is denied.
    static func antigravityChatProfile(home: String = NSHomeDirectory(), workingDirectory: String, executable: String,
                                       extraReadable: [String] = []) -> String {
        let home = canonical(home)
        // `~/.local/bin/agy` is a single binary; `~/.local` also holds other tools' data and stays closed.
        let runtime = runtimeRoots(forExecutable: executable, home: home).filter { $0 != home + "/.local" }
        return profile(home: home,
                       readOnly: [workingDirectory] + extraReadable + runtime,
                       readWrite: [home + "/.gemini"],
                       readFiles: [executable, home + "/Library/Keychains/login.keychain-db"])
    }

    /// Returns `/usr/bin/sandbox-exec -p <profile> <executable> <arguments...>`.
    static func wrap(executable: String, arguments: [String], profile: String) -> (executable: String, arguments: [String]) {
        (executablePath, ["-p", profile, executable] + arguments)
    }

    /// Install prefixes of a runtime inside the home folder: both the path as found and its resolved target
    /// (`~/.nvm/versions/node/v22/bin/codex` links into `lib/node_modules`), plus the node it needs.
    static func runtimeRoots(forExecutable executable: String, home: String = NSHomeDirectory()) -> [String] {
        var roots: [String] = []
        for path in [executable, canonical(executable)] {
            roots.append(installPrefix(of: path))
        }
        // Scripts such as codex start with `#!/usr/bin/env node`, so the node beside them must be readable.
        let directory = URL(fileURLWithPath: canonical(executable)).deletingLastPathComponent().path
        roots.append(installPrefix(of: directory + "/node"))
        // Outside the home folder reads are already allowed; a prefix of `/` or the home itself must never be re-allowed.
        let home = canonical(home)
        return unique(roots.map(canonical).filter { $0.hasPrefix(home + "/") })
    }

    /// `/x/y/bin/tool` gives `/x/y`; a binary that does not sit in a `bin` folder gives its own folder.
    static func installPrefix(of executable: String) -> String {
        let url = URL(fileURLWithPath: executable)
        let directory = url.deletingLastPathComponent()
        if directory.lastPathComponent == "bin" || directory.lastPathComponent == "sbin" {
            return directory.deletingLastPathComponent().path
        }
        return directory.path
    }

    /// Resolves symlinks (`/var` to `/private/var`, linked nvm folders) even for paths that do not exist yet.
    static func canonical(_ path: String) -> String {
        var url = URL(fileURLWithPath: path)
        var tail: [String] = []
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" {
            tail.insert(url.lastPathComponent, at: 0)
            url.deleteLastPathComponent()
        }
        // realpath, not resolvingSymlinksInPath: Foundation rewrites /private/var back to /var, which SBPL does not match.
        var resolved = url.path.withCString { pointer -> String in
            guard let result = realpath(pointer, nil) else { return url.path }
            defer { free(result) }
            return String(cString: result)
        }
        for component in tail { resolved += (resolved == "/" ? "" : "/") + component }
        return resolved
    }

    /// SBPL string literal: wrap in quotes, escape backslashes and quotes, drop control characters.
    static func quote(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: if scalar.value >= 0x20 { out.unicodeScalars.append(scalar) }
            }
        }
        return out + "\""
    }

    /// Folders strictly between `home` and `path` (exclusive of both), outermost first.
    static func ancestorFolders(of path: String, below home: String) -> [String] {
        guard path.hasPrefix(home + "/") else { return [] }
        var result: [String] = []
        var url = URL(fileURLWithPath: path).deletingLastPathComponent()
        while url.path.hasPrefix(home + "/") {
            result.insert(url.path, at: 0)
            url.deleteLastPathComponent()
        }
        return result
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}
