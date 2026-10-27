import Foundation

/// Finds command line tools without assuming where this machine keeps them.
/// A GUI-launched app has a minimal PATH, so the usual install locations are searched too.
enum CLILocator {
    static func find(_ name: String) -> String? {
        let manager = FileManager.default
        return searchDirectories().map { $0 + "/" + name }.first { manager.isExecutableFile(atPath: $0) }
    }

    static func searchDirectories() -> [String] {
        let home = NSHomeDirectory()
        var directories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
                           home + "/.bun/bin", home + "/.deno/bin", home + "/.volta/bin", home + "/.local/bin",
                           home + "/.claude/local",
                           "/Applications/Codex.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS"]
        let nvm = home + "/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm) {
            directories += versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { nvm + "/" + $0 + "/bin" }
        }
        directories += (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return directories
    }
}
