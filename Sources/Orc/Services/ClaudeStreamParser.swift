import Foundation

/// Reads `claude -p --output-format stream-json --verbose` lines and maps them onto the chat's activity steps,
/// so a Claude reply looks like a Codex one in the UI.
struct ClaudeStreamParser {
    struct Output: Equatable {
        var activities: [ChatActivity] = []
        /// Text of an assistant message, to show while the reply is still running.
        var text: String?
        /// The final answer, from the `result` line.
        var answer: String?
        /// The `result` line reported a failure.
        var error: String?
        /// All the text of the message being written so far, from streamed chunks (partial messages).
        var partialText: String?
    }

    private var openTools: [String: ChatActivity] = [:]
    /// Prompt size of the latest model call: what the conversation weighs in the context window right now.
    private var lastContext = 0
    // Partial messages: what each block of the message being streamed has so far.
    private var streamMessageID = UUID().uuidString
    private var streamBlocks: [Int: (kind: String, text: String)] = [:]

    mutating func parse(_ line: String) -> Output {
        guard line.first == "{", let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return Output() }
        switch type {
        case "system":
            guard object["subtype"] as? String == "init" else { return Output() }
            if let model = object["model"] as? String { WorkerKind.recordClaudeModel(model) }
            return Output(activities: [ChatActivity(id: "thread", kind: "log", title: "Session started", detail: object["model"] as? String, running: false)])
        case "assistant":
            return assistant(object)
        case "user":
            return toolResults(object)
        case "rate_limit_event":
            if let info = object["rate_limit_info"] as? [String: Any] {
                let windows = UsageLimits.parseClaude(info)
                if !windows.isEmpty {
                    let snapshot = UsageSnapshot(windows: windows, updatedAt: Date())
                    Task { @MainActor in UsageLimits.shared.record(snapshot, for: .claude) }
                }
            }
            return Output()
        case "stream_event":
            return streamEvent(object["event"] as? [String: Any] ?? [:])
        case "result":
            return result(object)
        default:
            return Output()
        }
    }

    /// Chunks of the message the model is writing now (`--include-partial-messages`): its thinking and its text, as they grow.
    private mutating func streamEvent(_ event: [String: Any]) -> Output {
        switch event["type"] as? String {
        case "message_start":
            streamMessageID = (event["message"] as? [String: Any])?["id"] as? String ?? UUID().uuidString
            streamBlocks = [:]
            return Output()
        case "content_block_start":
            guard let index = event["index"] as? Int, let block = event["content_block"] as? [String: Any],
                  let kind = block["type"] as? String, kind == "text" || kind == "thinking" else { return Output() }
            streamBlocks[index] = (kind, "")
            return Output()
        case "content_block_delta":
            guard let index = event["index"] as? Int, let delta = event["delta"] as? [String: Any], var block = streamBlocks[index] else { return Output() }
            let chunk = (delta["text"] as? String) ?? (delta["thinking"] as? String) ?? ""
            guard !chunk.isEmpty else { return Output() }
            block.text += chunk
            streamBlocks[index] = block
            var output = Output()
            let id = "\(streamMessageID)-\(index)"
            if block.kind == "thinking" {
                output.activities = [ChatActivity(id: id, kind: "thinking", title: "Thinking", detail: Self.clipped(block.text), running: true)]
            } else {
                output.activities = [ChatActivity(id: id, kind: "message", title: "Writing", detail: Self.clipped(block.text, limit: 1500), running: true)]
                output.partialText = streamBlocks.sorted { $0.key < $1.key }.filter { $0.value.kind == "text" }.map(\.value.text).joined(separator: "\n\n")
            }
            return output
        default:
            return Output()
        }
    }

    private mutating func assistant(_ object: [String: Any]) -> Output {
        guard let message = object["message"] as? [String: Any], message["model"] as? String != "<synthetic>",
              let blocks = message["content"] as? [[String: Any]] else { return Output() }
        let messageID = message["id"] as? String ?? UUID().uuidString
        if let usage = message["usage"] as? [String: Any] {
            let size = (usage["input_tokens"] as? Int ?? 0) + (usage["cache_read_input_tokens"] as? Int ?? 0) + (usage["cache_creation_input_tokens"] as? Int ?? 0)
            if size > 0 { lastContext = size }
        }
        var output = Output()
        var texts: [String] = []
        for (index, block) in blocks.enumerated() {
            switch block["type"] as? String {
            case "text":
                guard let text = (block["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
                texts.append(text)
                output.activities.append(ChatActivity(id: "\(messageID)-\(index)", kind: "message", title: "Agent message", detail: Self.clipped(text, limit: 1500), running: false))
            case "thinking":
                guard let text = (block["thinking"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
                output.activities.append(ChatActivity(id: "\(messageID)-\(index)", kind: "thinking", title: "Thought", detail: Self.clipped(text), running: false))
            case "tool_use":
                guard let id = block["id"] as? String else { continue }
                let step = Self.toolStep(id: id, name: block["name"] as? String ?? "tool", input: block["input"] as? [String: Any] ?? [:])
                openTools[id] = step
                output.activities.append(step)
            default:
                continue
            }
        }
        output.text = texts.isEmpty ? nil : texts.joined(separator: "\n\n")
        return output
    }

    private mutating func toolResults(_ object: [String: Any]) -> Output {
        guard let message = object["message"] as? [String: Any], let blocks = message["content"] as? [[String: Any]] else { return Output() }
        var output = Output()
        for block in blocks where block["type"] as? String == "tool_result" {
            guard let id = block["tool_use_id"] as? String, var step = openTools.removeValue(forKey: id) else { continue }
            let failed = block["is_error"] as? Bool == true
            let content = Self.resultText(block["content"])
            step.running = false
            step.title = failed ? "Failed: " + step.title : step.title
            step.detail = Self.clipped([step.detail, content].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: "\n\n"))
            output.activities.append(step)
        }
        return output
    }

    private func result(_ object: [String: Any]) -> Output {
        let text = (object["result"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if object["is_error"] as? Bool == true {
            let message = text.isEmpty ? "Claude Code failed (\(object["terminal_reason"] as? String ?? "unknown reason"))." : text
            return Output(activities: [ChatActivity(id: UUID().uuidString, kind: "error", title: "Error", detail: Self.clipped(message), running: false)], error: message)
        }
        // Same "input N, output M tokens" wording as Codex, so the chat can total it for either engine.
        let usage = object["usage"] as? [String: Any]
        let input = (usage?["input_tokens"] as? Int ?? 0) + (usage?["cache_read_input_tokens"] as? Int ?? 0) + (usage?["cache_creation_input_tokens"] as? Int ?? 0)
        let context = lastContext > 0 ? ", context \(lastContext)" : ""
        // The CLI reports each model's context window (1M for the 5.5 models, 200k for older ones); the chat's meter uses it.
        let windows = (object["modelUsage"] as? [String: Any])?.values.compactMap { ($0 as? [String: Any])?["contextWindow"] as? Int } ?? []
        let window = windows.max().map { $0 > 0 ? ", window \($0)" : "" } ?? ""
        let detail = usage.map { _ in "input \(input), output \(usage?["output_tokens"] as? Int ?? 0) tokens" + context + window }
        return Output(activities: [ChatActivity(id: UUID().uuidString, kind: "log", title: "Turn finished", detail: detail, running: false)], answer: text)
    }

    private static func toolStep(id: String, name: String, input: [String: Any]) -> ChatActivity {
        let target = (input["file_path"] as? String) ?? (input["pattern"] as? String) ?? (input["path"] as? String)
        switch name {
        case "Read": return ChatActivity(id: id, kind: "files", title: "Reading file", detail: target, running: true)
        case "Glob": return ChatActivity(id: id, kind: "files", title: "Finding files", detail: target, running: true)
        case "Grep": return ChatActivity(id: id, kind: "search", title: "Searching files", detail: target, running: true)
        default: return ChatActivity(id: id, kind: "tool", title: "Calling \(name)", detail: target, running: true)
        }
    }

    /// A tool result is a string or a list of text blocks.
    private static func resultText(_ content: Any?) -> String {
        if let text = content as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let blocks = content as? [[String: Any]] ?? []
        return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func clipped(_ text: String, limit: Int = 4000) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }
}
