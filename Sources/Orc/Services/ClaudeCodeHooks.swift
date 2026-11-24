import Foundation

/// Claude Code and Codex hook events as island activities, one set per session:
///
/// - `UserPromptSubmit`: the session works; a live process with the project, the prompt and a running time.
/// - `PreToolUse`: the same process says which tool runs.
/// - `PermissionRequest`: a question with Allow and Deny. The answer goes back to Claude Code as the hook's output; with
///   no answer within `answerSeconds` the hook prints nothing and Claude Code asks in the terminal as usual.
/// - `Notification` (`idle_prompt`, `permission_prompt`, `agent_needs_input`): waits for the user in the terminal.
/// - `Stop`: the turn ended; the work process ends and "Done" waits until it is dismissed or the next prompt.
/// - `Interrupt` and `SessionEnd`: stop the active timer and show the final status.
///
/// Event fields after https://code.claude.com/docs/en/hooks.md (checked 2026-11-08).
@MainActor
final class ClaudeCodeHooks {
    /// How long a permission question waits in the island before Claude Code asks in the terminal instead.
    nonisolated static let answerSeconds: Double = 45
    static let tint = "#D97757"

    private var started: [String: Date] = [:]

    /// The text the hook prints: a decision for `PermissionRequest`, else nothing.
    func handle(_ payload: [String: Any], source: IslandSource) async -> String {
        guard let event = payload["hook_event_name"] as? String, let session = payload["session_id"] as? String, !session.isEmpty else { return "" }
        let island = IslandService.shared
        let codex = source.key == "codex"
        let tint = codex ? "#83DCF6" : Self.tint
        let timerKey = "\(source.key)/\(session)"
        let project = (payload["cwd"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? source.name
        let work = "work-\(session)", done = "done-\(session)", wait = "wait-\(session)", ask = "ask-\(session)"
        switch event {
        case "UserPromptSubmit":
            started[timerKey] = Date()
            island.end(appID: source.id, key: done)
            island.end(appID: source.id, key: wait)
            let detail = codex ? "Working" : Self.oneLine(payload["prompt"] as? String) ?? "Working"
            island.update(appID: source.id, key: work, content: working(source: source, project: project, detail: detail, timerKey: timerKey, tint: tint))
        case "PreToolUse":
            island.end(appID: source.id, key: wait)
            let tool = payload["tool_name"] as? String ?? "a tool"
            let detail = Self.describe(tool: tool, input: payload["tool_input"] as? [String: Any])
            island.update(appID: source.id, key: work, content: working(source: source, project: project, detail: detail, timerKey: timerKey, tint: tint))
        case "PostToolUse" where codex:
            island.end(appID: source.id, key: wait)
        case "PermissionRequest" where codex:
            var waiting = IslandContent(icon: "hand.raised.fill", title: "Codex · \(project) needs approval",
                                        subtitle: "Review the request in Codex", tint: tint)
            waiting.level = .attention
            island.update(appID: source.id, key: wait, content: waiting)
        case "PermissionRequest":
            let tool = payload["tool_name"] as? String ?? "a tool"
            var question = IslandContent(icon: "hand.raised.fill", title: "\(source.name) · \(project): allow \(tool)?",
                                         subtitle: Self.describe(tool: tool, input: payload["tool_input"] as? [String: Any]),
                                         tint: tint,
                                         actions: [.init(id: "allow", title: "Allow", icon: "checkmark"), .init(id: "deny", title: "Deny", icon: "xmark")])
            question.level = .attention
            let answer = await IslandIngress.shared.ask(source: source, key: ask, content: question, timeout: Self.answerSeconds)
            switch answer {
            case "allow": return Self.decision(["behavior": "allow"])
            case "deny": return Self.decision(["behavior": "deny", "message": "The user denied this from the Orc island."])
            default: return ""
            }
        case "Notification":
            let type = payload["notification_type"] as? String ?? ""
            guard ["idle_prompt", "permission_prompt", "agent_needs_input", "elicitation_dialog"].contains(type) else { return "" }
            var waiting = IslandContent(icon: "terminal.fill", title: "\(source.name) · \(project) needs you",
                                        subtitle: Self.oneLine(payload["message"] as? String) ?? "Waiting in the terminal", tint: tint)
            waiting.level = .attention
            island.update(appID: source.id, key: wait, content: waiting)
        case "Stop", "Interrupt", "SessionEnd":
            // A stop hook that makes the agent carry on fires Stop again.
            guard event != "Stop" || payload["stop_hook_active"] as? Bool != true else { return "" }
            island.end(appID: source.id, key: work)
            island.end(appID: source.id, key: ask)
            island.end(appID: source.id, key: wait)
            let start = started.removeValue(forKey: timerKey)
            guard event != "SessionEnd" || start != nil else { return "" }
            let took = start.map { IslandContent.clock(Date().timeIntervalSince($0), roundingUp: false) }
            let status = event == "Interrupt" ? "Interrupted" : event == "SessionEnd" ? "Session ended" : "Done"
            let detail = codex ? nil : Self.oneLine(payload["last_assistant_message"] as? String)
            var finished = IslandContent(icon: event == "Interrupt" ? "stop.circle.fill" : "checkmark.circle.fill",
                                         title: "\(source.name) · \(project): \(status)", subtitle: detail, trailing: took, tint: tint)
            finished.level = .attention
            island.update(appID: source.id, key: done, content: finished)
        default:
            break
        }
        return ""
    }

    private func working(source: IslandSource, project: String, detail: String, timerKey: String, tint: String) -> IslandContent {
        var content = IslandContent(icon: source.icon, title: "\(source.name) · \(project)", subtitle: detail, tint: tint)
        if started[timerKey] == nil { started[timerKey] = Date() }
        content.startedAt = started[timerKey]
        return content
    }

    /// "Bash: npm test", "Edit: AppStore.swift", or the tool's name.
    static func describe(tool: String, input: [String: Any]?) -> String {
        let input = input ?? [:]
        if let command = oneLine(input["command"] as? String) { return "\(tool): \(command)" }
        if let path = input["file_path"] as? String ?? input["path"] as? String { return "\(tool): \(URL(fileURLWithPath: path).lastPathComponent)" }
        if let pattern = oneLine(input["pattern"] as? String) { return "\(tool): \(pattern)" }
        if let url = input["url"] as? String { return "\(tool): \(url)" }
        if let description = oneLine(input["description"] as? String) { return "\(tool): \(description)" }
        return tool
    }

    static func oneLine(_ text: String?) -> String? {
        guard let text else { return nil }
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return line.isEmpty ? nil : String(line.prefix(140))
    }

    static func decision(_ decision: [String: Any]) -> String {
        let output: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]]
        guard let data = try? JSONSerialization.data(withJSONObject: output, options: [.sortedKeys]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Connecting

    nonisolated static var settingsURL: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json") }

    /// The hook command, with the path quoted for `sh -c`.
    nonisolated static var command: String { "\"$HOME/Library/Application Support/OrcPM/bin/orc-island\" hook claude-code" }

    /// Events Orc listens to, with the `timeout` (seconds) each hook gets. Events that take a matcher get "*".
    nonisolated static let events: [(name: String, matcher: Bool, timeout: Int)] = [
        ("UserPromptSubmit", false, 10), ("PreToolUse", true, 10), ("PermissionRequest", true, Int(answerSeconds) + 15),
        ("Notification", true, 10), ("Stop", false, 10), ("SessionEnd", true, 10),
    ]

    nonisolated static var codexURL: URL {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        return home.appendingPathComponent("hooks.json")
    }

    nonisolated static let codexCommand = "\"$HOME/Library/Application Support/OrcPM/bin/orc-island\" hook codex"
    nonisolated static let codexEvents: [(name: String, matcher: Bool, timeout: Int)] = [
        ("UserPromptSubmit", false, 3), ("PreToolUse", false, 3), ("PostToolUse", false, 3),
        ("PermissionRequest", false, 3), ("Stop", false, 3), ("Interrupt", false, 3), ("SessionEnd", false, 3),
    ]

    /// Whether the settings file already runs Orc's hook.
    nonisolated static func isConnected(settingsURL: URL = settingsURL, command: String = command) -> Bool {
        guard let text = try? String(contentsOf: settingsURL, encoding: .utf8) else { return false }
        return text.contains(command.replacingOccurrences(of: "\"", with: "\\\""))
    }

    nonisolated enum ConnectError: LocalizedError {
        case unreadable(URL)
        var errorDescription: String? {
            if case .unreadable(let url) = self { return "Invalid hook configuration at \(url.path)." }
            return nil
        }
    }

    /// Installs or removes Orc’s hooks and backs up the existing settings file alongside it.
    nonisolated static func setConnected(_ connect: Bool, settingsURL: URL = settingsURL, command: String = command,
                                         events: [(name: String, matcher: Bool, timeout: Int)] = events) throws {
        let manager = FileManager.default
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: settingsURL), !data.isEmpty {
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ConnectError.unreadable(settingsURL) }
            root = object
            let backup = settingsURL.appendingPathExtension("orc-backup")
            try? manager.removeItem(at: backup)
            try manager.copyItem(at: settingsURL, to: backup)
        }
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        for event in events {
            // Drop Orc's own entries first, so connecting twice never doubles them.
            var groups = (hooks[event.name] as? [[String: Any]] ?? []).compactMap { group -> [String: Any]? in
                var group = group
                let handlers = (group["hooks"] as? [[String: Any]] ?? []).filter { ($0["command"] as? String) != command }
                if handlers.isEmpty { return nil }
                group["hooks"] = handlers
                return group
            }
            if connect {
                var group: [String: Any] = ["hooks": [["type": "command", "command": command, "timeout": event.timeout]]]
                if event.matcher { group["matcher"] = "*" }
                groups.append(group)
            }
            hooks[event.name] = groups.isEmpty ? nil : groups
        }
        root["hooks"] = hooks.isEmpty ? nil : hooks
        try manager.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: settingsURL, options: .atomic)
    }
}
