import Foundation

/// A shell command the chat proposes. It is data until the user approves it in the transcript; then the host runs it.
struct ChatShellRequest: Codable, Equatable {
    var command: String
    var reason: String?
    /// pending, running, done, denied or expired (a request left over from an earlier launch never runs).
    var status = "pending"
    var exitCode: Int32?
    var output: String?
    var timedOut: Bool?
    var folder: String?

    static let marker = "```orc-shell"
    static let maxCommandLength = 4000

    private enum CodingKeys: String, CodingKey { case command, reason, status, exitCode, output, timedOut, folder }

    init(command: String, reason: String? = nil) {
        self.command = command
        self.reason = reason
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        command = try container.decode(String.self, forKey: .command)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? "pending"
        exitCode = try container.decodeIfPresent(Int32.self, forKey: .exitCode)
        output = try container.decodeIfPresent(String.self, forKey: .output)
        timedOut = try container.decodeIfPresent(Bool.self, forKey: .timedOut)
        folder = try container.decodeIfPresent(String.self, forKey: .folder)
    }

    /// The first fenced `orc-shell` block of a reply, and the reply without it.
    static func extract(from response: String) -> (request: Self, visibleText: String)? {
        guard let start = response.range(of: marker),
              let end = response[start.upperBound...].range(of: "```") else { return nil }
        let json = response[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let request = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)) else { return nil }
        let command = request.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty, command.count <= maxCommandLength else { return nil }
        var clean = request
        clean.command = command
        clean.status = "pending"
        clean.exitCode = nil
        clean.output = nil
        clean.timedOut = nil
        let visible = String(response[..<start.lowerBound]) + String(response[end.upperBound...])
        return (clean, visible.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Runs an approved command in the user's login shell, with a time limit and a cap on the output.
enum ChatShellRunner {
    static let timeout: TimeInterval = 120
    static let outputLimit = 12_000

    struct Result: Equatable {
        let exitCode: Int32
        let output: String
        let timedOut: Bool
    }

    static func run(_ command: String, in folder: URL, timeout: TimeInterval = timeout) async -> Result {
        await Task.detached { runBlocking(command, in: folder, timeout: timeout) }.value
    }

    /// Keeps the start and the end of long output, where the command and its error usually are.
    static func truncated(_ text: String, limit: Int = outputLimit) -> String {
        guard text.count > limit else { return text }
        let head = text.prefix(limit / 3)
        let tail = text.suffix(limit - limit / 3)
        return head + "\n… \(text.count - limit) characters left out …\n" + tail
    }

    private static func runBlocking(_ command: String, in folder: URL, timeout: TimeInterval) -> Result {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = folder
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        process.environment = ProcessInfo.processInfo.environment.merging(["TERM": "dumb", "NO_COLOR": "1"]) { _, new in new }

        let lock = NSLock()
        var collected = Data()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            lock.lock(); collected.append(chunk); lock.unlock()
        }
        do { try process.run() } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            return Result(exitCode: 127, output: "Could not start the shell: \(error.localizedDescription)", timedOut: false)
        }

        var timedOut = false
        let timer = DispatchWorkItem {
            guard process.isRunning else { return }
            timedOut = true
            // Children first, so the pipe is not held open by something the shell started.
            let kill = Process()
            kill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            kill.arguments = ["-TERM", "-P", "\(process.processIdentifier)"]
            try? kill.run()
            kill.waitUntilExit()
            process.terminate()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
        process.waitUntilExit()
        timer.cancel()
        Thread.sleep(forTimeInterval: 0.05)
        pipe.fileHandleForReading.readabilityHandler = nil
        lock.lock()
        let text = String(decoding: collected, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        lock.unlock()
        return Result(exitCode: process.terminationStatus, output: truncated(text), timedOut: timedOut)
    }
}
