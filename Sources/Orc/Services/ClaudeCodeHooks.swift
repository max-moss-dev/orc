import AppKit
import Foundation

struct AgentSessionDestination: Equatable, Sendable {
    let source: String
    let session: String
    let directory: String?

    var desktopURL: URL? {
        if source == "codex", let id = UUID(uuidString: session) {
            return URL(string: "codex://threads/\(id.uuidString.lowercased())")
        }
        guard source == "claude-code", session.hasPrefix("local_"),
              session.dropFirst(6).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              session.count > 6 else { return nil }
        var components = URLComponents()
        components.scheme = "claude"
        components.host = "code"
        components.path = "/continue"
        components.queryItems = [URLQueryItem(name: "session", value: session)]
        return components.url
    }

    var projectURL: URL? {
        guard let directory, directory.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: directory, isDirectory: true)
    }

    var resumeCommand: (tool: String, arguments: [String])? {
        guard let id = UUID(uuidString: session)?.uuidString.lowercased() else { return nil }
        switch source {
        case "codex": return ("codex", ["resume", id])
        case "claude-code": return ("claude", ["--resume", id])
        default: return nil
        }
    }

    @MainActor private static func key(_ code: CGKeyCode, command: Bool) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            if command { event?.flags = .maskCommand }
            event?.post(tap: .cghidEventTap)
        }
    }

    enum SendResult { case started, handedToApp, failed }

    /// A session the Claude app owns (it has a record in the app's session store). A second process resuming it would
    /// run in parallel with the app and the app would never show the turn.
    var isDesktopSession: Bool {
        source == "claude-code" && (session.hasPrefix("local_") || mappedClaudeDesktopURL() != nil)
    }

    /// Sends `text` to the session as its next prompt. A terminal session is resumed headless (`claude -p --resume`,
    /// `codex exec resume`) and answers through the same hooks as any turn. A session owned by the Claude app cannot be
    /// reached from outside: the text goes to the clipboard and the session opens, to paste it there.
    @MainActor func send(_ text: String) -> SendResult {
        if isDesktopSession {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            open()
            // With Accessibility access Orc pastes and sends it in the app, once the app is in front.
            if AXIsProcessTrusted() {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_300_000_000)
                    guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.anthropic.claudefordesktop" else { return }
                    Self.key(9, command: true)
                    try? await Task.sleep(nanoseconds: 200_000_000)
                    Self.key(36, command: false)
                }
                return .started
            }
            return .handedToApp
        }
        guard let id = UUID(uuidString: session)?.uuidString.lowercased() else { return .failed }
        let tool: String, arguments: [String]
        switch source {
        case "claude-code": (tool, arguments) = ("claude", ["-p", text, "--resume", id])
        case "codex": (tool, arguments) = ("codex", ["exec", "resume", id, text])
        default: return .failed
        }
        guard let executable = CLILocator.find(tool) else { return .failed }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        // Orc may itself have been started from an agent session: its variables would make the child act as part of it.
        process.environment = ProcessInfo.processInfo.environment.filter {
            !($0.key.hasPrefix("CLAUDE") || $0.key.hasPrefix("ANTHROPIC") || $0.key.hasPrefix("CODEX"))
        }.merging(["PATH": (CLILocator.searchDirectories() + ["/usr/bin", "/bin"]).joined(separator: ":")]) { _, new in new }
        if let directory = projectURL?.path, FileManager.default.fileExists(atPath: directory) {
            process.currentDirectoryURL = URL(fileURLWithPath: directory)
        }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return (try? process.run()) != nil ? .started : .failed
    }

    var mayOpenSession: Bool { desktopURL != nil || resumeCommand != nil }

    @MainActor func open() {
        Task {
            let url: URL?
            if source == "claude-code", desktopURL == nil, UUID(uuidString: session) != nil {
                url = await Task.detached(priority: .userInitiated) { mappedClaudeDesktopURL() }.value
            } else {
                url = desktopURL
            }
            if let url, NSWorkspace.shared.open(url) { return }
            if let command = resumeCommand, let executable = CLILocator.find(command.tool) {
                let agent = source == "codex" ? "Codex" : "Claude Code"
                let title = projectURL.map { "\(agent) · \($0.lastPathComponent)" } ?? agent
                AgentSessionTerminal.open(key: "\(source)/\(session)", title: title, directory: projectURL?.path,
                                          executable: executable, arguments: command.arguments)
            } else {
                let alert = NSAlert()
                alert.messageText = "Couldn’t open the agent session"
                alert.informativeText = "Orc couldn’t find an app or command that can resume this session."
                alert.runModal()
            }
        }
    }

    func mappedClaudeDesktopURL() -> URL? {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions", isDirectory: true)
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey],
                                                        options: [.skipsHiddenFiles]) else { return nil }
        for case let file as URL in files where file.pathExtension == "json" && file.lastPathComponent.hasPrefix("local_") {
            guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_000_000,
                  let data = try? Data(contentsOf: file),
                  let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let cliID = record["cliSessionId"] as? String,
                  cliID.caseInsensitiveCompare(session) == .orderedSame else { continue }
            return AgentSessionDestination(source: source, session: file.deletingPathExtension().lastPathComponent,
                                           directory: directory).desktopURL
        }
        return nil
    }
}

/// Claude Code and Codex hook events as island activities, one set per session:
///
/// - `UserPromptSubmit`: the session works; a live process with the project, the prompt and a running time.
/// - `PreToolUse`: the same process says which tool runs.
/// - `PermissionRequest`: a question with Allow and Deny. The answer goes back to Claude Code as the hook's output; with
///   no answer within `answerSeconds` the hook prints nothing and Claude Code asks in the terminal as usual.
/// - `Notification`: shows actionable permission, input and elicitation notices.
/// - `Stop`: the turn ended; its completion stays available until dismissed or the session continues.
/// - `Interrupt` and `SessionEnd`: stop the active timer and show the final status.
///
/// Event fields after https://code.claude.com/docs/en/hooks.md (checked 2026-11-08).
@MainActor
final class ClaudeCodeHooks {
    /// How long a permission question waits in the island before Claude Code asks in the terminal instead.
    nonisolated static let answerSeconds: Double = 45
    static let tint = "#D97757"

    private struct Run {
        let startedAt: Date
        var prompt: String? = nil
        var directory: String? = nil
        var lastEvent = Date()
        var transcript: String? = nil
        var source: IslandSource? = nil
        var session = ""
    }

    private var runs: [String: Run] = [:]
    /// "Needs you" rows, by `source/session`, with the transcript to watch: a session that carries on writing it was answered elsewhere.
    private var waits: [String: Run] = [:]
    /// A transcript write this long after the notice is not the notice itself.
    nonisolated static let waitGraceSeconds: TimeInterval = 3
    nonisolated static let waitStaleSeconds: TimeInterval = 3600
    private var sweeper: Timer?
    /// A run with no hook event and no transcript write for this long is taken to be dead (a killed or scheduled session never sends Stop).
    nonisolated static let staleSeconds: TimeInterval = 600

    private func startSweeping() {
        guard sweeper == nil else { return }
        sweeper = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweepStale() }
        }
    }

    func sweepStale(now: Date = Date()) {
        for (key, run) in runs {
            var last = run.lastEvent
            if let path = run.transcript, let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date { last = max(last, date) }
            guard now.timeIntervalSince(last) > Self.staleSeconds, let source = run.source else { continue }
            clearPending(source: source, session: run.session, timerKey: key)
            IslandService.shared.end(appID: source.id, key: "work-" + run.session, announceStop: false)
            runs[key] = nil
        }
        for (key, run) in waits {
            guard let source = run.source else { waits[key] = nil; continue }
            var answered = false
            if let path = run.transcript, let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date {
                answered = date.timeIntervalSince(run.startedAt) > Self.waitGraceSeconds
            }
            guard answered || now.timeIntervalSince(run.startedAt) > Self.waitStaleSeconds else { continue }
            IslandService.shared.end(appID: source.id, key: "wait-" + run.session, announceStop: false)
            waits[key] = nil
        }
    }

    private func clearWait(source: IslandSource, session: String, timerKey: String) {
        waits[timerKey] = nil
        IslandService.shared.end(appID: source.id, key: "wait-\(session)", announceStop: false)
    }

    private func clearPending(source: IslandSource, session: String, timerKey: String) {
        IslandIngress.shared.cancelAsk(source: source.id, key: "ask-\(session)")
        clearWait(source: source, session: session, timerKey: timerKey)
    }

    /// The text the hook prints: a decision for `PermissionRequest`, else nothing.
    func handle(_ payload: [String: Any], source: IslandSource) async -> String {
        guard let event = payload["hook_event_name"] as? String, let session = payload["session_id"] as? String, !session.isEmpty else { return "" }
        let island = IslandService.shared
        let codex = source.key == "codex"
        let tint = codex ? "#83DCF6" : Self.tint
        let timerKey = "\(source.key)/\(session)"
        let directory = (payload["cwd"] as? String) ?? runs[timerKey]?.directory
        let destination = AgentSessionDestination(source: source.key, session: session, directory: directory)
        let project = destination.projectURL?.lastPathComponent ?? source.name
        startSweeping()
        if runs[timerKey] != nil {
            runs[timerKey]?.lastEvent = Date()
            runs[timerKey]?.source = source
            runs[timerKey]?.session = session
            if let path = payload["transcript_path"] as? String { runs[timerKey]?.transcript = path }
        }
        let work = "work-\(session)", done = "done-\(session)", ask = "ask-\(session)"
        switch event {
        case "SessionStart" where !codex && runs[timerKey] == nil:
            clearPending(source: source, session: session, timerKey: timerKey)
            island.end(appID: source.id, key: done, announceStop: false)
        case "UserPromptSubmit":
            clearPending(source: source, session: session, timerKey: timerKey)
            island.end(appID: source.id, key: done, announceStop: false)
            runs[timerKey] = Run(startedAt: Date(), prompt: Self.oneLine(payload["prompt"] as? String), directory: directory,
                                 transcript: payload["transcript_path"] as? String, source: source, session: session)
            let detail = codex ? "Working" : Self.oneLine(payload["prompt"] as? String) ?? "Working"
            island.update(appID: source.id, key: work, content: working(source: source, project: project, detail: detail, timerKey: timerKey, tint: tint, destination: destination))
        case "PreToolUse", "PostToolUse", "PostToolUseFailure":
            clearWait(source: source, session: session, timerKey: timerKey)
            island.end(appID: source.id, key: done, announceStop: false)
            if event == "PreToolUse" {
                let tool = payload["tool_name"] as? String ?? "a tool"
                let detail = Self.describe(tool: tool, input: payload["tool_input"] as? [String: Any])
                island.update(appID: source.id, key: work, content: working(source: source, project: project, detail: detail, timerKey: timerKey, tint: tint, destination: destination))
                if let path = payload["transcript_path"] as? String { runs[timerKey]?.transcript = path }
            } else {
                IslandIngress.shared.cancelAsk(source: source.id, key: ask, toolResult: payload)
            }
        case "PermissionRequest" where codex:
            var waiting = IslandContent(icon: "hand.raised.fill", title: "Codex · \(project) needs approval",
                                        subtitle: "Review the request in Codex", tint: tint)
            waiting.level = .attention
            island.update(appID: source.id, key: "wait-\(session)", content: waiting)
        case "PermissionRequest" where payload["tool_name"] as? String == "AskUserQuestion":
            // The session's own question with choices: answer it from the island when it is one question of up to 3 options.
            let input = payload["tool_input"] as? [String: Any] ?? [:]
            let questions = input["questions"] as? [[String: Any]] ?? []
            let firstQuestion = questions.first?["question"] as? String
            guard questions.count == 1, let question = firstQuestion,
                  questions[0]["multiSelect"] as? Bool != true,
                  let options = (questions[0]["options"] as? [[String: Any]])?.compactMap({ $0["label"] as? String }),
                  (2...3).contains(options.count) else {
                showWait(source: source, session: session, timerKey: timerKey, project: project, tint: tint,
                         message: firstQuestion, transcript: payload["transcript_path"] as? String)
                return ""
            }
            var dialog = IslandContent(icon: "questionmark.bubble.fill", title: "\(source.name) · \(project) asks", subtitle: question, tint: tint,
                                    actions: options.enumerated().map { .init(id: "opt-\($0.offset)", title: $0.element) })
            dialog.level = .attention
            // Labelled option buttons need the alarm layout; the compact row draws their titles over the text.
            dialog.alarm = true
            let answer = await askPermission(source: source, key: ask, content: dialog, payload: payload)
            guard let answer, answer.hasPrefix("opt-"), let index = Int(answer.dropFirst(4)), options.indices.contains(index) else { return "" }
            var updated = input
            updated["answers"] = [question: options[index]]
            return Self.decision(["behavior": "allow", "updatedInput": updated])
        case "PermissionRequest":
            let tool = payload["tool_name"] as? String ?? "a tool"
            var question = IslandContent(icon: "hand.raised.fill", title: "\(source.name) · \(project): allow \(tool)?",
                                         subtitle: Self.describe(tool: tool, input: payload["tool_input"] as? [String: Any]),
                                         tint: tint,
                                         actions: [.init(id: "allow", title: "Allow", icon: "checkmark"), .init(id: "deny", title: "Deny", icon: "xmark")])
            question.level = .attention
            let answer = await askPermission(source: source, key: ask, content: question, payload: payload)
            switch answer {
            case "allow": return Self.decision(["behavior": "allow"])
            case "deny": return Self.decision(["behavior": "deny", "message": "The user denied this from the Orc island."])
            default: return ""
            }
        case "Notification":
            let type = payload["notification_type"] as? String ?? ""
            if ["elicitation_complete", "elicitation_response"].contains(type) {
                clearWait(source: source, session: session, timerKey: timerKey)
                return ""
            }
            // Claude also sends idle_prompt after ordinary replies. Only actionable notifications get an attention row.
            guard ["permission_prompt", "agent_needs_input", "elicitation_dialog", "elicitation_url_dialog"].contains(type) else { return "" }
            showWait(source: source, session: session, timerKey: timerKey, project: project, tint: tint,
                     message: payload["message"] as? String, transcript: payload["transcript_path"] as? String)
        case "Stop", "Interrupt", "SessionEnd":
            // A stop hook that makes the agent carry on fires Stop again.
            guard event != "Stop" || payload["stop_hook_active"] as? Bool != true else { return "" }
            island.end(appID: source.id, key: work, announceStop: false)
            clearPending(source: source, session: session, timerKey: timerKey)
            let run = runs.removeValue(forKey: timerKey)
            let wasReported = island.activities.contains { $0.appID == source.id && $0.key == done }
            if event == "SessionEnd", run == nil {
                if !codex { island.end(appID: source.id, key: done, announceStop: false) }
                return ""
            }
            guard run != nil || !wasReported else { return "" }
            let took = run.map { IslandContent.clock(Date().timeIntervalSince($0.startedAt), roundingUp: false) }
            let status = event == "Interrupt" ? "Interrupted" : event == "SessionEnd" ? "Session ended" : "Done"
            let location = destination.projectURL.map { ($0.path as NSString).abbreviatingWithTildeInPath }
            let detail = Self.oneLine(payload["last_assistant_message"] as? String) ?? run?.prompt
            let subtitle = [detail, location].compactMap { $0 }.joined(separator: " · ")
            var finished = IslandContent(title: "\(source.name) · \(project): \(status)", subtitle: subtitle, trailing: took)
            finished.level = codex ? .attention : .history
            finished.status = event == "Interrupt" ? .warning : .success
            if destination.mayOpenSession {
                finished.sessionDestination = destination
                finished.actions = [.init(id: "open-agent-session",
                                          title: "Open Session",
                                          icon: "arrow.up.right.square")]
            }
            // Preserve the full reply for reading and following up from the island.
            if let reply = (payload["last_assistant_message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !reply.isEmpty {
                finished.fullText = String(reply.prefix(20_000))
                if codex {
                    let offered = Self.offeredReplies(transcript: payload["transcript_path"] as? String ?? run?.transcript)
                    finished.replyQuestion = offered.question
                    finished.replyOptions = Array(offered.options.prefix(4))
                }
            }
            // A new turn replaces any older completion for the same session.
            if wasReported { island.end(appID: source.id, key: done, announceStop: false) }
            island.update(appID: source.id, key: done, content: finished)
        default:
            break
        }
        return ""
    }

    private func showWait(source: IslandSource, session: String, timerKey: String, project: String, tint: String,
                          message: String?, transcript: String?) {
        let island = IslandService.shared
        island.end(appID: source.id, key: "done-\(session)", announceStop: false)
        var waiting = IslandContent(icon: "terminal.fill", title: "\(source.name) · \(project) needs you",
                                    subtitle: Self.oneLine(message) ?? "Waiting in the terminal", tint: tint)
        waiting.level = .attention
        island.update(appID: source.id, key: "wait-\(session)", content: waiting)
        waits[timerKey] = Run(startedAt: Date(), transcript: transcript, source: source, session: session)
    }

    private func askPermission(source: IslandSource, key: String, content: IslandContent, payload: [String: Any]) async -> String? {
        let name = payload["tool_name"] as? String
        let input = payload["tool_input"] as? [String: Any] ?? [:]
        return await IslandIngress.shared.ask(source: source, key: key, content: content, timeout: Self.answerSeconds) { result in
            name != nil && name == result["tool_name"] as? String
                && NSDictionary(dictionary: input).isEqual(to: result["tool_input"] as? [String: Any] ?? [:])
        }
    }

    private func working(source: IslandSource, project: String, detail: String, timerKey: String, tint: String,
                         destination: AgentSessionDestination) -> IslandContent {
        var content = IslandContent(icon: source.icon, title: "\(source.name) · \(project)", subtitle: detail, tint: tint)
        if runs[timerKey] == nil { runs[timerKey] = Run(startedAt: Date(), directory: destination.directory, source: source, session: destination.session) }
        content.quiet = source.key == "claude-code"
        content.startedAt = runs[timerKey]?.startedAt
        return content
    }

    /// The question and answer buttons the agent offered at the end of its last turn: the `actions` of a `wrap_up` tool
    /// call in the session transcript (what the Claude app shows under a reply).
    nonisolated static func offeredReplies(transcript path: String?) -> (question: String?, options: [String]) {
        guard let path, let handle = FileHandle(forReadingAtPath: path) else { return (nil, []) }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 400_000 ? size - 400_000 : 0)
        let text = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        for line in text.split(separator: "\n").reversed() {
            guard let data = line.data(using: .utf8), let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let message = entry["message"] as? [String: Any] else { continue }
            let blocks = message["content"] as? [[String: Any]] ?? []
            if entry["type"] as? String == "user", !blocks.contains(where: { $0["type"] as? String == "tool_result" }) { break }
            for block in blocks.reversed() where block["type"] as? String == "tool_use" && (block["name"] as? String ?? "").hasSuffix("wrap_up") {
                let input = block["input"] as? [String: Any] ?? [:]
                let actions = (input["actions"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
                return (input["ask"] as? String, actions)
            }
        }
        return (nil, [])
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

    private nonisolated static let continuationEvents: [(name: String, matcher: Bool, timeout: Int)] = [
        ("PostToolUse", true, 10), ("PostToolUseFailure", true, 10),
    ]

    /// Events Orc listens to, with the `timeout` (seconds) each hook gets. Events that take a matcher get "*".
    nonisolated static let events: [(name: String, matcher: Bool, timeout: Int)] = [
        ("SessionStart", true, 10), ("UserPromptSubmit", false, 10), ("PreToolUse", true, 10), ("PermissionRequest", true, Int(answerSeconds) + 15),
        ("Notification", true, 10), ("Stop", false, 10), ("SessionEnd", true, 10),
    ] + continuationEvents

    nonisolated static func installContinuationHooksIfNeeded(settingsURL: URL = settingsURL) throws {
        guard isConnected(settingsURL: settingsURL),
              let root = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any],
              let hooks = root["hooks"] as? [String: Any] else { return }
        let missing = continuationEvents.filter { event in
            let groups = hooks[event.name] as? [[String: Any]] ?? []
            return !groups.contains { group in
                let handlers = group["hooks"] as? [[String: Any]] ?? []
                return handlers.contains { $0["command"] as? String == command }
            }
        }
        if !missing.isEmpty { try setConnected(true, settingsURL: settingsURL, events: missing) }
    }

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
