import Foundation

/// Reads `agy -p --output-format stream-json` lines and maps them onto the chat's activity steps, so an Antigravity reply
/// looks like a Codex or Claude one in the UI. Antigravity numbers its steps: a step is the user input, a model response
/// (streamed as `text_delta` chunks) or a tool call, each reported as ACTIVE and then DONE or ERROR.
struct AntigravityStreamParser {
    typealias Output = ClaudeStreamParser.Output

    private var conversation = UUID().uuidString
    /// Text of each response step so far, by step index.
    private var responses: [Int: String] = [:]
    /// Prompt size of the latest model call: what the conversation weighs in the context window right now.
    private var lastContext = 0
    /// Whether a "Thinking" step is showing: Antigravity sends nothing while the model thinks, which with a high effort can take
    /// minutes, so the chat would look stuck.
    private var thinking = false
    private var thinkingRound = 0
    private var thinkingTokens = 0
    /// Response steps in the order they came, grouped into chains. A response that Antigravity cut off at the model's output limit
    /// and then asked to continue is one chain with the continuation: its pieces are joined with no gap, so an app's JSON that
    /// runs over the limit stays in one piece. A new chain starts with every other response, and the last chain is the answer.
    private var chains: [[Int]] = []
    private var continuing = false
    static let cutOffNotice = "exceeded the output token limit"

    mutating func parse(_ line: String) -> Output {
        // Antigravity tells the model "Your previous response was cut off because it exceeded the output token limit" and lets it
        // carry on. Not a failure: say so in the steps, and join what follows to the response that was cut.
        if line.contains(Self.cutOffNotice) {
            continuing = !chains.isEmpty
            return Output(activities: [ChatActivity(id: "\(conversation)-continue-\(chains.count)", kind: "log", title: "Reply was long",
                                                     detail: "It reached the model's output limit; Antigravity asked the model to continue.", running: false)])
        }
        guard line.first == "{", let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = object["event"] as? String else { return Output() }
        switch event {
        case "init":
            if let id = object["conversation_id"] as? String, !id.isEmpty { conversation = id }
            let model = (object["init"] as? [String: Any])?["model"] as? String
            return Output(activities: [ChatActivity(id: "thread", kind: "log", title: "Session started", detail: model, running: false)])
        case "step_update":
            return step(object["step_update"] as? [String: Any] ?? [:])
        case "result":
            var output = result(object["result"] as? [String: Any] ?? [:])
            if thinking { output.activities.insert(stopThinking(), at: 0) }
            return output
        default:
            return Output()
        }
    }

    private mutating func step(_ step: [String: Any]) -> Output {
        guard let index = step["step_index"] as? Int else { return Output() }
        let state = step["state"] as? String ?? ""
        let type = step["step_type"] as? String
        if let usage = step["usage"] as? [String: Any] {
            if let input = usage["input_tokens"] as? Int, input > 0 { lastContext = input + (usage["cache_read_tokens"] as? Int ?? 0) }
            thinkingTokens += usage["thinking_tokens"] as? Int ?? 0
        }
        // The user's turn reached the model: it thinks until its next response or tool call, and sends nothing meanwhile.
        if type == "user_input", state == "DONE" { return startThinking() }
        var output = content(step, index: index, state: state, type: type)
        if thinking, type == "agent_response" || type == "tool", !output.activities.isEmpty {
            output.activities.insert(stopThinking(), at: 0)
        }
        // After a tool ran, the model thinks again before it answers.
        if type == "tool", state != "ACTIVE" {
            output.activities.append(contentsOf: startThinking().activities)
        }
        return output
    }

    private mutating func startThinking() -> Output {
        guard !thinking else { return Output() }
        thinking = true
        thinkingRound += 1
        thinkingTokens = 0
        return Output(activities: [ChatActivity(id: thinkingID, kind: "thinking", title: "Thinking", detail: nil, running: true)])
    }

    private mutating func stopThinking() -> ChatActivity {
        thinking = false
        let detail = thinkingTokens > 0 ? "\(thinkingTokens) thinking tokens" : nil
        return ChatActivity(id: thinkingID(round: thinkingRound), kind: "thinking", title: "Thought", detail: detail, running: false)
    }

    private var thinkingID: String { thinkingID(round: thinkingRound) }

    private func thinkingID(round: Int) -> String { "\(conversation)-thinking-\(round)" }

    private mutating func content(_ step: [String: Any], index: Int, state: String, type: String?) -> Output {
        let id = "\(conversation)-\(index)"
        switch type {
        case "agent_response":
            if let chunk = step["text_delta"] as? String { responses[index, default: ""] += chunk }
            if responses[index] != nil, !chains.joined().contains(index) {
                if continuing, !chains.isEmpty { chains[chains.count - 1].append(index) } else { chains.append([index]) }
                continuing = false
            }
            let text = (responses[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return Output() }
            let done = state != "ACTIVE"
            var output = Output()
            output.activities = [ChatActivity(id: id, kind: "message", title: done ? "Agent message" : "Writing",
                                              detail: Self.clipped(text, limit: 1500), running: !done)]
            output.partialText = chains.map { chainText($0) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            if done { output.text = text }
            return output
        case "tool":
            let info = step["tool_info"] as? [String: Any] ?? [:]
            let name = step["tool_name"] as? String ?? info["name"] as? String ?? "tool"
            var activity = Self.toolStep(id: id, name: name, parameters: info["parameters"] as? [String: Any] ?? [:])
            switch state {
            case "ACTIVE":
                return Output(activities: [activity])
            case "ERROR":
                let message = (info["error"] as? [String: Any])?["message"] as? String
                activity.running = false
                activity.title = "Failed: " + activity.title
                activity.detail = Self.joined(activity.detail, message)
                return Output(activities: [activity])
            default:
                activity.running = false
                activity.detail = Self.joined(activity.detail, Self.text(info["output"]))
                return Output(activities: [activity])
            }
        default:
            return Output()
        }
    }

    private func result(_ result: [String: Any]) -> Output {
        var activities: [ChatActivity] = []
        // Headless Antigravity cannot ask for permission, so it ends the turn on what would need it; say so instead of failing silently.
        let denied = (result["denied_actions"] as? [[String: Any]] ?? []).map { $0["display_name"] as? String ?? $0["action"] as? String ?? "an action" }
        for name in denied {
            activities.append(ChatActivity(id: UUID().uuidString, kind: "log", title: "Not allowed in Chat", detail: name, running: false))
        }
        let text = (result["response"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard result["status"] as? String == "SUCCESS" else {
            let reason = (result["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let message = reason ?? (text.isEmpty ? "Antigravity failed (\(result["finished_reason"] as? String ?? "unknown reason"))." : text)
            activities.append(ChatActivity(id: UUID().uuidString, kind: "error", title: "Error", detail: Self.clipped(message), running: false))
            return Output(activities: activities, error: message)
        }
        // Same "input N, output M tokens" wording as Codex and Claude, so the chat can total it for any engine.
        let usage = result["usage"] as? [String: Any]
        let context = lastContext > 0 ? ", context \(lastContext)" : ""
        let detail = usage.map { "input \($0["input_tokens"] as? Int ?? 0), output \($0["output_tokens"] as? Int ?? 0) tokens" + context }
        activities.append(ChatActivity(id: UUID().uuidString, kind: "log", title: "Turn finished", detail: detail, running: false))
        // The result holds only the last response; earlier ones (before a tool call) were plans, already shown as steps.
        // After a cut-off the result only holds the last piece, so the answer is the whole chain.
        let chain = chains.last.map(chainText) ?? ""
        var answer = (chains.last?.count ?? 0) > 1 && !chain.isEmpty ? chain
            : text.isEmpty ? responses.sorted { $0.key < $1.key }.last?.value.trimmingCharacters(in: .whitespacesAndNewlines) : text
        if answer?.isEmpty ?? true, !denied.isEmpty {
            answer = "Antigravity stopped because it wanted to use \(denied.joined(separator: ", ")), which Chat does not allow. Ask again, or rephrase so it does not need that."
        }
        return Output(activities: activities, answer: answer)
    }

    /// The text of the response steps of one chain, joined with no gap, so a cut-off response and its continuation read as one.
    private func chainText(_ indices: [Int]) -> String {
        indices.map { responses[$0] ?? "" }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func toolStep(id: String, name: String, parameters: [String: Any]) -> ChatActivity {
        let keys = ["Path", "AbsolutePath", "DirectoryPath", "SearchPath", "File", "CommandLine", "Query", "Pattern", "Url"]
        let target = keys.lazy.compactMap { parameters[$0] as? String }.first ?? parameters.values.lazy.compactMap { $0 as? String }.first
        switch name {
        case "read_file", "view_file": return ChatActivity(id: id, kind: "files", title: "Reading file", detail: target, running: true)
        case "list_dir", "find_by_name", "list_files": return ChatActivity(id: id, kind: "files", title: "Finding files", detail: target, running: true)
        case "grep_search", "search_files", "codebase_search": return ChatActivity(id: id, kind: "search", title: "Searching files", detail: target, running: true)
        case "run_command": return ChatActivity(id: id, kind: "command", title: "Running command", detail: target, running: true)
        default: return ChatActivity(id: id, kind: "tool", title: "Calling \(name)", detail: target, running: true)
        }
    }

    private static func text(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let value, JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value) {
            return String(decoding: data, as: UTF8.self)
        }
        return nil
    }

    private static func joined(_ first: String?, _ second: String?) -> String? {
        let parts = [first, second].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : clipped(parts.joined(separator: "\n\n"))
    }

    private static func clipped(_ text: String, limit: Int = 4000) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
}
