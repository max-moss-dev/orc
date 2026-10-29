import Foundation

struct ChatModelOption: Identifiable, Equatable {
    let id: String
    let name: String
    var efforts: [String] = ["low", "medium", "high"]
}

enum ChatLoginState: Equatable {
    case signedIn, signedOut, unknown
}

struct ChatEngineStatus: Equatable {
    var executable: String?
    var version: String?
    var login: ChatLoginState
}

/// What differs between the CLIs that can run the Chat: where they live, which models they offer, how to ask them
/// for a reply and how to explain a failure.
extension WorkerKind {
    var chatName: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        }
    }

    var chatExecutable: String? {
        switch self {
        case .codex:
            let bundled = "/Applications/Codex.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
            let paths = [bundled, "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
                + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/codex" }
            return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
        case .claude:
            return CLILocator.find("claude")
        }
    }

    var installHint: String {
        switch self {
        case .codex: "Install Codex and sign in with ChatGPT, then try again. See Configuration for details."
        case .claude: "Install Claude Code and sign in by running `claude` in Terminal, then try again."
        }
    }

    var loginHint: String {
        switch self {
        case .codex: "Sign in to Codex by running `codex login` in Terminal, then try again."
        case .claude: "Sign in to Claude Code by running `claude` in Terminal, then try again."
        }
    }

    var documentationURL: URL {
        switch self {
        case .codex: URL(string: "https://developers.openai.com/codex/cli")!
        case .claude: URL(string: "https://code.claude.com/docs/en/overview")!
        }
    }

    var defaultChatModel: String {
        switch self {
        case .codex: "gpt-6.1-sol"
        case .claude: "sonnet"
        }
    }

    /// Codex's own list of models, kept current by the CLI.
    static var codexModelsCache: Data? {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"]
            .map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        return try? Data(contentsOf: home.appendingPathComponent("models_cache.json"))
    }

    var chatModels: [ChatModelOption] {
        switch self {
        case .codex:
            return Self.codexModelOptions(cache: Self.codexModelsCache)
        case .claude:
            return ["opus", "sonnet", "haiku"].map { ChatModelOption(id: $0, name: Self.claudeModelName(alias: $0)) }
        }
    }

    /// Claude Code takes aliases (opus, sonnet, haiku) that move to newer models over time. The version shown is the one
    /// the CLI last reported for that alias in a reply, or the release current when this Orc was built.
    static let claudeVersionsKey = "OrcClaudeModelVersions"
    static let claudeFallbackVersions = ["opus": "5.5", "sonnet": "5.5", "haiku": "5.5"]

    static func claudeModelName(alias: String, defaults: UserDefaults = .standard) -> String {
        let seen = defaults.dictionary(forKey: claudeVersionsKey) as? [String: String] ?? [:]
        let version = seen[alias] ?? claudeFallbackVersions[alias]
        return alias.capitalized + (version.map { " " + $0 } ?? "")
    }

    /// Remembers the version from a full model id such as "claude-sonnet-5-5" or "claude-opus-5-5-20261001".
    static func recordClaudeModel(_ id: String, defaults: UserDefaults = .standard) {
        let parts = id.lowercased().split(separator: "-").map(String.init)
        guard parts.count >= 4, parts[0] == "claude", Int(parts[2]) != nil, Int(parts[3]) != nil, parts[3].count <= 2 else { return }
        var seen = defaults.dictionary(forKey: claudeVersionsKey) as? [String: String] ?? [:]
        seen[parts[1]] = parts[2] + "." + parts[3]
        defaults.set(seen, forKey: claudeVersionsKey)
    }

    /// The listed models from Codex's own `models_cache.json`, or the default model alone when the cache is missing.
    static func codexModelOptions(cache: Data?) -> [ChatModelOption] {
        let fallback = [ChatModelOption(id: WorkerKind.codex.defaultChatModel, name: "GPT-6.1 Sol")]
        guard let cache, let root = try? JSONSerialization.jsonObject(with: cache) as? [String: Any],
              let models = root["models"] as? [[String: Any]] else { return fallback }
        var seen = Set<String>()
        let options = models.compactMap { entry -> ChatModelOption? in
            guard entry["visibility"] as? String == "list",
                  let slug = entry["slug"] as? String, seen.insert(slug).inserted else { return nil }
            let name = (entry["display_name"] as? String ?? slug)
                .replacingOccurrences(of: "-Sol", with: " Sol")
                .replacingOccurrences(of: "-Astra", with: " Astra")
                .replacingOccurrences(of: "-Luna", with: " Luna")
                .replacingOccurrences(of: "-Terra", with: " Terra")
            let efforts = (entry["supported_reasoning_levels"] as? [[String: Any]])?.compactMap { $0["effort"] as? String } ?? ["low", "medium", "high"]
            return ChatModelOption(id: slug, name: name, efforts: efforts)
        }
        return options.isEmpty ? fallback : options
    }

    /// The cheapest, fastest listed Codex model, judged from Codex's own `models_cache.json`: descriptions that say
    /// fast, affordable or efficient first, then names like mini, nano, lite or luna; newer (lower priority number) wins a tie.
    static func smallestCodexModel(cache: Data?) -> String? {
        guard let cache, let root = try? JSONSerialization.jsonObject(with: cache) as? [String: Any],
              let models = root["models"] as? [[String: Any]] else { return nil }
        func rank(_ entry: [String: Any]) -> Int? {
            let text = (entry["description"] as? String ?? "").lowercased()
            let slug = (entry["slug"] as? String ?? "").lowercased()
            if text.contains("fast and affordable") { return 0 }
            if text.contains("affordable") || text.contains("fast and efficient") || text.contains("efficient") { return 1 }
            if ["mini", "nano", "lite", "luna", "flash"].contains(where: { slug.contains($0) }) { return 2 }
            return nil
        }
        return models
            .filter { $0["visibility"] as? String == "list" && $0["slug"] is String }
            .compactMap { entry in rank(entry).map { (entry, $0) } }
            .min { ($0.1, $0.0["priority"] as? Int ?? .max) < ($1.1, $1.0["priority"] as? Int ?? .max) }
            .flatMap { $0.0["slug"] as? String }
    }

    /// A conversation's stored model when this engine offers it, otherwise the engine's default (a Codex id never reaches Claude).
    static func resolvedChatModel(_ stored: String?, in models: [ChatModelOption], default fallback: String) -> String {
        stored.flatMap { id in models.contains { $0.id == id } ? id : nil } ?? fallback
    }

    /// The stored effort when the model supports it, otherwise medium (or the model's first level).
    static func resolvedChatEffort(_ stored: String?, levels: [String]) -> String {
        stored.flatMap { levels.contains($0) ? $0 : nil } ?? (levels.contains("medium") ? "medium" : levels.first ?? "low")
    }

    /// The chosen engine; before any choice, the one that is installed (Codex first).
    static func chatEngine(chosen: WorkerKind?, isInstalled: (WorkerKind) -> Bool) -> WorkerKind {
        chosen ?? [.codex, .claude].first(where: isInstalled) ?? .codex
    }

    static func codexChatArguments(directory: String, sandbox: String, model: String, reasoningEffort: String?, imagePaths: [String]) -> [String] {
        [
            "exec",
            "--cd", directory,
            "--skip-git-repo-check",
            "--json",
            "--sandbox", sandbox,
            "--model", model,
        ] + (reasoningEffort.map { ["-c", "model_reasoning_effort=\"\($0)\""] } ?? [])
            + imagePaths.flatMap { ["--image", $0] } + ["-"]
    }

    /// Non-interactive reply with only Read, Glob and Grep. The prompt goes in through stdin. `--safe-mode` keeps the user's hooks,
    /// plugins, skills and CLAUDE.md out of the reply, `dontAsk` denies anything that would prompt, and `--add-dir` lets Read open attached images.
    static func claudeChatArguments(model: String, effort: String?, imageDirectories: [String]) -> [String] {
        [
            "-p",
            "--output-format", "stream-json",
            "--verbose",
            "--model", model,
        ] + (effort.map { ["--effort", $0] } ?? []) + [
            "--tools", "Read,Glob,Grep",
            "--permission-mode", "dontAsk",
            "--strict-mcp-config",
            "--safe-mode",
            "--no-session-persistence",
        ] + imageDirectories.flatMap { ["--add-dir", $0] }
    }

    /// Claude has no image flag; it looks at attached images through its Read tool.
    static func claudeChatPrompt(_ prompt: String, imagePaths: [String]) -> String {
        guard !imagePaths.isEmpty else { return prompt }
        return prompt + "\n\nAttached images (open each with the Read tool before answering):\n" + imagePaths.map { "- \($0)" }.joined(separator: "\n")
    }

    var versionArguments: [String] { ["--version"] }

    var loginStatusArguments: [String] {
        switch self {
        case .codex: ["login", "status"]
        case .claude: ["auth", "status"]
        }
    }

    /// Turns a CLI failure into something the user can act on; unknown failures pass through.
    func readableChatError(_ raw: String) -> String {
        let text = raw.lowercased()
        if text.contains("not logged in") || text.contains("/login") || text.contains("unauthorized") || text.contains("login required") {
            return loginHint
        }
        if text.contains("rate limit") || text.contains("usage limit") || text.contains("too many requests") {
            return "\(chatName) reached its usage limit. Try again later."
        }
        if text.contains("unknown option") {
            return "This version of \(chatName) is too old for Orc. Update it, then try again."
        }
        return raw
    }

    /// Version and login state of the installed CLI, from `--version` and the CLI's own login check.
    func chatStatus() async -> ChatEngineStatus {
        guard let executable = chatExecutable else { return ChatEngineStatus(executable: nil, version: nil, login: .unknown) }
        let version = await Self.capture(executable, versionArguments)
        let login = await Self.capture(executable, loginStatusArguments)
        return ChatEngineStatus(
            executable: executable,
            version: version.flatMap { $0.status == 0 ? $0.output : nil },
            login: login.map { $0.status == 0 ? .signedIn : .signedOut } ?? .unknown
        )
    }

    private static func capture(_ executable: String, _ arguments: [String]) async -> (status: Int32, output: String)? {
        await Task.detached {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.environment = CLIEnvironment.build(forExecutableAtPath: executable)
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { if process.isRunning { process.terminate() } }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return (process.terminationStatus, output.components(separatedBy: "\n").first ?? output)
        }.value
    }
}
