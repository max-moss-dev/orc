import Foundation

enum ChatReplyEvent {
    case started
    case updated(String)
    case completed(String)
    case failed(String)
}

final class ChatReplySession {
    private let process = Process()
    private let outputPipe = Pipe()
    private let errorPipe = Pipe()
    private let inputPipe = Pipe()
    private var visibleOutputBuffer = ""
    private var latestRenderedSnapshot = ""
    private var stdoutLineBuffer = ""
    private var stderrLineBuffer = ""
    private let eventHandler: @MainActor (ChatReplyEvent) -> Void

    init(eventHandler: @escaping @MainActor (ChatReplyEvent) -> Void) {
        self.eventHandler = eventHandler
    }

    func start(
        input: String,
        projectPath: String?,
        worker: WorkerKind,
        model: String,
        settings: AppSettings,
        memory: [TaskMemoryEntry]
    ) {
        let command = command(
            input: input,
            projectPath: projectPath,
            worker: worker,
            model: model,
            settings: settings,
            memory: memory
        )

        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        process.environment = CLIEnvironment.build(forExecutableAtPath: command.executable)
        if let currentDirectory = command.currentDirectory, !currentDirectory.isEmpty {
            process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory, isDirectory: true)
        }
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.consume(handle.availableData, isError: false)
        }
        errorPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.consume(handle.availableData, isError: true)
        }

        process.terminationHandler = { [weak self] process in
            guard let self else { return }
            self.outputPipe.fileHandleForReading.readabilityHandler = nil
            self.errorPipe.fileHandleForReading.readabilityHandler = nil
            self.flushLineBuffers()
            let finalOutput = self.visibleOutputBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in
                if process.terminationStatus == 0 {
                    self.eventHandler(.completed(finalOutput))
                } else {
                    let message = finalOutput.isEmpty
                        ? "Chat worker exited with status \(process.terminationStatus)."
                        : finalOutput
                    self.eventHandler(.failed(message))
                }
            }
        }

        do {
            try process.run()
            if let standardInput = command.standardInput {
                inputPipe.fileHandleForWriting.write(Data(standardInput.utf8))
            }
            inputPipe.fileHandleForWriting.closeFile()
            Task { @MainActor in
                self.eventHandler(.started)
            }
        } catch {
            Task { @MainActor in
                self.eventHandler(.failed("Could not start chat worker: \(error.localizedDescription)"))
            }
        }
    }

    func terminate() {
        guard process.isRunning else { return }
        process.terminate()
    }

    private func command(
        input: String,
        projectPath: String?,
        worker: WorkerKind,
        model: String,
        settings: AppSettings,
        memory: [TaskMemoryEntry]
    ) -> (executable: String, arguments: [String], standardInput: String?, currentDirectory: String?) {
        let prompt = """
        You are Orc, a concise and helpful chat assistant inside a local macOS control plane.

        Answer the user's message directly.
        - Do not output JSON.
        - Do not mention internal routing or manager logic.
        - Keep the answer practical and concise.
        - If the user is really asking Orc to do work in a project, say that Orc can queue a task.

        User message:
        \(input)

        Relevant Orc memory:
        \(RulesOrchestrator.memorySummary(for: input, memory: memory))
        """

        let currentDirectory = projectPath ?? settings.selectedProjectPath ?? FileManager.default.currentDirectoryPath

        switch worker {
        case .codex:
            return (
                settings.codexPath,
                [
                    "exec",
                    "--cd", currentDirectory,
                    "--skip-git-repo-check",
                    "--json",
                    "--sandbox", "workspace-write",
                    "--model", model,
                    "-"
                ],
                prompt,
                currentDirectory
            )
        case .claude:
            return (
                settings.claudePath,
                [
                    "--print",
                    "--output-format", "stream-json",
                    "--permission-mode", "default",
                    "--model", model,
                    prompt
                ],
                nil,
                currentDirectory
            )
        case .gemini:
            return (
                settings.geminiPath ?? AppSettings.defaultGeminiPath,
                ["-m", model, "-p", prompt],
                nil,
                currentDirectory
            )
        }
    }

    private func consume(_ data: Data, isError: Bool) {
        guard !data.isEmpty, let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            return
        }

        if isError {
            stderrLineBuffer += text
            consumeCompleteLines(from: &stderrLineBuffer, isError: true)
            emitPartialVisibleText(from: stderrLineBuffer, isError: true)
        } else {
            stdoutLineBuffer += text
            consumeCompleteLines(from: &stdoutLineBuffer, isError: false)
            emitPartialVisibleText(from: stdoutLineBuffer, isError: false)
        }
    }

    private func consumeCompleteLines(from buffer: inout String, isError: Bool) {
        while let newlineIndex = buffer.firstIndex(of: "\n") {
            let line = String(buffer[..<newlineIndex])
            buffer.removeSubrange(...newlineIndex)
            consumeLine(line, isError: isError)
        }
    }

    private func flushLineBuffers() {
        if !stdoutLineBuffer.isEmpty {
            consumeLine(stdoutLineBuffer, isError: false)
            stdoutLineBuffer = ""
        }
        if !stderrLineBuffer.isEmpty {
            consumeLine(stderrLineBuffer, isError: true)
            stderrLineBuffer = ""
        }
    }

    private func consumeLine(_ rawLine: String, isError: Bool) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        guard let visibleText = Self.visibleText(from: line, isError: isError), !visibleText.isEmpty else {
            return
        }

        appendVisibleOutput(visibleText)
        publishSnapshot(visibleOutputBuffer)
    }

    private func appendVisibleOutput(_ text: String) {
        if visibleOutputBuffer.isEmpty {
            visibleOutputBuffer = text
        } else if !visibleOutputBuffer.contains(text) {
            visibleOutputBuffer += "\n" + text
        }
    }

    private func emitPartialVisibleText(from buffer: String, isError: Bool) {
        let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let partial = Self.partialVisibleText(from: trimmed, isError: isError) else { return }

        let snapshot: String
        if visibleOutputBuffer.isEmpty {
            snapshot = partial
        } else if partial == visibleOutputBuffer || partial.isEmpty {
            snapshot = visibleOutputBuffer
        } else {
            snapshot = visibleOutputBuffer + "\n" + partial
        }

        publishSnapshot(snapshot)
    }

    private func publishSnapshot(_ snapshot: String) {
        let trimmed = snapshot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != latestRenderedSnapshot else { return }
        latestRenderedSnapshot = trimmed
        Task { @MainActor in
            self.eventHandler(.updated(trimmed))
        }
    }

    private static func visibleText(from line: String, isError: Bool) -> String? {
        if let jsonText = visibleTextFromJSONLine(line) {
            return jsonText
        }

        if isMachineReadableNoise(line) {
            return nil
        }

        if isError {
            let lowercased = line.lowercased()
            if lowercased.contains(" warn ")
                || lowercased.contains("warning")
                || lowercased.contains("failed to initialize mcp client during shutdown")
                || lowercased.contains("codex_core_plugins::manifest") {
                return nil
            }
            return "[stderr] \(line)"
        }

        return line
    }

    private static func partialVisibleText(from buffer: String, isError: Bool) -> String? {
        if let text = visibleTextFromJSONLine(buffer) {
            return text
        }

        if let text = partialJSONStringValue(after: "\"text\":\"", in: buffer) {
            return text
        }

        if let result = partialJSONStringValue(after: "\"result\":\"", in: buffer) {
            return result
        }

        if isError {
            return nil
        }

        if isMachineReadableNoise(buffer) {
            return nil
        }

        return buffer
    }

    private static func visibleTextFromJSONLine(_ line: String) -> String? {
        guard line.first == "{", let data = line.data(using: .utf8) else {
            return nil
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        if let item = object["item"] as? [String: Any] {
            if item["type"] as? String == "agent_message", let text = item["text"] as? String {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }

            if let message = item["message"] as? [String: Any],
               let content = message["content"] as? String {
                return content.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        if let type = object["type"] as? String {
            switch type {
            case "assistant", "message":
                return stringValue(named: "text", in: object)
                    ?? stringValue(named: "content", in: object)
            case "result":
                return stringValue(named: "result", in: object)
            default:
                return nil
            }
        }

        return nil
    }

    private static func isMachineReadableNoise(_ line: String) -> Bool {
        let lowercased = line.lowercased()
        if lowercased.contains("\"type\":\"item.")
            || lowercased.contains("\"type\":\"turn.completed\"")
            || lowercased.contains("\"type\":\"web_search\"")
            || lowercased.contains("\"web_search\"")
            || lowercased.contains("\"usage\"")
            || lowercased.contains("\"input_tokens\"")
            || lowercased.contains("\"reasoning_output_tokens\"")
            || lowercased.contains("codex_mcp::rmcp_client")
            || lowercased.contains("codex_core_plugins::manifest") {
            return true
        }

        if line.first == "{" || line.first == "}" {
            return true
        }

        return false
    }

    private static func stringValue(named key: String, in object: [String: Any]) -> String? {
        guard let value = object[key] as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func partialJSONStringValue(after marker: String, in text: String) -> String? {
        guard let range = text.range(of: marker, options: .backwards) else { return nil }

        let fragment = text[range.upperBound...]
        var result = ""
        var iterator = fragment.makeIterator()
        var isEscaped = false

        while let char = iterator.next() {
            if isEscaped {
                switch char {
                case "n": result.append("\n")
                case "r": result.append("\r")
                case "t": result.append("\t")
                case "\\": result.append("\\")
                case "\"": result.append("\"")
                case "/": result.append("/")
                case "b": result.append("\u{08}")
                case "f": result.append("\u{0C}")
                case "u":
                    var hex = ""
                    for _ in 0..<4 {
                        guard let digit = iterator.next() else {
                            isEscaped = false
                            let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
                            return trimmed.isEmpty ? nil : trimmed
                        }
                        hex.append(digit)
                    }
                    if let scalar = UInt32(hex, radix: 16).flatMap(UnicodeScalar.init) {
                        result.unicodeScalars.append(scalar)
                    }
                default:
                    result.append(char)
                }
                isEscaped = false
                continue
            }

            if char == "\\" {
                isEscaped = true
                continue
            }

            if char == "\"" {
                break
            }

            result.append(char)
        }

        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
