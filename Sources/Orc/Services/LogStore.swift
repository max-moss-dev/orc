import Foundation

enum LogLevel: String, Codable, CaseIterable, Comparable {
    case debug, info, warn, error

    var rank: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warn: return 2
        case .error: return 3
        }
    }

    static func < (lhs: LogLevel, rhs: LogLevel) -> Bool { lhs.rank < rhs.rank }
}

/// One line of the Orc log. `app` is the app's runtime id (its folder name), or nil for the host itself.
struct LogEntry: Identifiable, Equatable {
    var id: Int
    var time: Date
    var level: LogLevel
    /// host, page, backend, tool, web or chat.
    var source: String
    var app: String?
    var message: String
}

struct LogQuery {
    enum Scope: Hashable {
        case all
        case host
        case app(String)
    }

    var scope: Scope = .all
    var sources: Set<String>?
    var minLevel: LogLevel = .debug
    var text: String?
    var since: Date?
    var limit = 200

    func matches(_ entry: LogEntry) -> Bool {
        switch scope {
        case .all: break
        case .host: if entry.app != nil { return false }
        case .app(let key): if entry.app != key { return false }
        }
        if let sources, !sources.contains(entry.source) { return false }
        if entry.level < minLevel { return false }
        if let since, entry.time < since { return false }
        if let text, !text.isEmpty, entry.message.range(of: text, options: .caseInsensitive) == nil { return false }
        return true
    }
}

/// Keeps secrets out of logs, since logs are read by agents and may be shared.
enum LogRedactor {
    private static let patterns: [NSRegularExpression] = [
        #"(?i)(bearer\s+)[A-Za-z0-9._~+/=-]{8,}"#,
        #"(?i)((?:api[_-]?key|token|secret|password|passwd|authorization)["']?\s*[:=]\s*["']?)[^\s"',;&]{4,}"#,
        #"\b(sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|AIza[0-9A-Za-z_-]{20,})"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    static func redact(_ text: String) -> String {
        var result = text
        for (index, pattern) in patterns.enumerated() {
            let range = NSRange(result.startIndex..., in: result)
            result = pattern.stringByReplacingMatches(in: result, range: range, withTemplate: index == 2 ? "[redacted]" : "$1[redacted]")
        }
        return result
    }
}

/// The Orc log: a ring buffer in memory for the viewer and the chat, and a JSON-lines file on disk for people and agents.
/// Everything writes here (the host, app pages, app backends, tool calls); nothing leaves the Mac.
final class LogStore: @unchecked Sendable {
    static let shared = LogStore()

    static let maxMessageLength = 4000
    static let defaultFileURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Orc", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("orc.jsonl")
    }()

    let fileURL: URL
    private let capacity: Int
    private let maxFileBytes: Int
    private let lock = NSLock()
    private let io = DispatchQueue(label: "ai.orc.pm.logstore")
    private var buffer: [LogEntry] = []
    private var nextID = 1
    private var fileSize = 0
    private let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private struct Line: Codable {
        var t: String
        var level: String
        var source: String
        var app: String?
        var message: String
    }

    init(fileURL: URL = LogStore.defaultFileURL, capacity: Int = 5000, maxFileBytes: Int = 5_000_000) {
        self.fileURL = fileURL
        self.capacity = capacity
        self.maxFileBytes = maxFileBytes
        fileSize = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? 0
        preload()
    }

    // MARK: Writing

    func record(_ level: LogLevel, source: String, app: String? = nil, _ message: String) {
        let text = Self.clip(LogRedactor.redact(message))
        let time = Date()
        lock.lock()
        let entry = LogEntry(id: nextID, time: time, level: level, source: source, app: app, message: text)
        nextID += 1
        buffer.append(entry)
        if buffer.count > capacity { buffer.removeFirst(buffer.count - capacity) }
        let stamp = formatter.string(from: time)
        lock.unlock()
        let line = Line(t: stamp, level: level.rawValue, source: source, app: app, message: text)
        io.async { [self] in append(line) }
    }

    private func append(_ line: Line) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard var data = try? encoder.encode(line) else { return }
        data.append(0x0A)
        if fileSize + data.count > maxFileBytes { rotate() }
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: fileURL)
        }
        fileSize += data.count
    }

    private func rotate() {
        let old = fileURL.deletingPathExtension().appendingPathExtension("1.jsonl")
        try? FileManager.default.removeItem(at: old)
        try? FileManager.default.moveItem(at: fileURL, to: old)
        fileSize = 0
    }

    func clear() {
        lock.lock()
        buffer.removeAll()
        lock.unlock()
        io.sync {
            try? FileManager.default.removeItem(at: fileURL)
            try? FileManager.default.removeItem(at: fileURL.deletingPathExtension().appendingPathExtension("1.jsonl"))
            fileSize = 0
        }
    }

    /// Waits until everything recorded so far is on disk. For tests and for exporting.
    func flush() { io.sync {} }

    // MARK: Reading

    /// The newest `limit` matching entries, oldest first.
    func entries(_ query: LogQuery = LogQuery()) -> [LogEntry] {
        lock.lock()
        let all = buffer
        lock.unlock()
        let matching = all.filter(query.matches)
        return Array(matching.suffix(max(1, query.limit)))
    }

    /// Runtime ids of the apps that have logged, most recent last.
    func apps() -> [String] {
        lock.lock()
        let all = buffer
        lock.unlock()
        var seen: [String] = []
        for entry in all.reversed() {
            if let app = entry.app, !seen.contains(app) { seen.append(app) }
        }
        return seen.reversed()
    }

    private func preload() {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return }
        defer { try? handle.close() }
        let window = UInt64(768 * 1024)
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > window ? size - window : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8) else { return }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        let decoder = JSONDecoder()
        var loaded: [LogEntry] = []
        for line in lines.suffix(capacity) {
            guard let parsed = try? decoder.decode(Line.self, from: Data(line.utf8)),
                  let time = formatter.date(from: parsed.t), let level = LogLevel(rawValue: parsed.level) else { continue }
            loaded.append(LogEntry(id: nextID, time: time, level: level, source: parsed.source, app: parsed.app, message: parsed.message))
            nextID += 1
        }
        buffer = loaded
    }

    // MARK: Formatting

    func format(_ entries: [LogEntry], appName: (String) -> String = { $0 }) -> String {
        entries.map { entry in
            let who = entry.app.map(appName) ?? "orc"
            return "\(formatter.string(from: entry.time)) \(entry.level.rawValue.uppercased()) \(entry.source) \(who): \(entry.message)"
        }.joined(separator: "\n")
    }

    static func clip(_ text: String) -> String {
        text.count > maxMessageLength ? String(text.prefix(maxMessageLength)) + "…" : text
    }

    // MARK: Chat tool

    /// Arguments of the `orc_logs` chat tool, all optional.
    private struct ToolArguments: Decodable {
        var app: String?
        var level: String?
        var source: String?
        var query: String?
        var minutes: Double?
        var limit: Int?
    }

    static let toolCharacterLimit = 12_000

    /// Runs the `orc_logs` tool: a text answer for the chat. `resolveApp` turns an app name or id into its log key.
    func runTool(arguments: String, resolveApp: (String) -> String?, appName: (String) -> String) -> (ok: Bool, text: String) {
        let parsed = (try? JSONDecoder().decode(ToolArguments.self, from: Data(arguments.utf8))) ?? ToolArguments()
        var query = LogQuery()
        if let app = parsed.app?.trimmingCharacters(in: .whitespaces), !app.isEmpty {
            if app.lowercased() == "orc" || app.lowercased() == "host" {
                query.scope = .host
            } else if let key = resolveApp(app) {
                query.scope = .app(key)
            } else {
                return (false, "No app named \(app). Apps that have logged: " + (apps().map(appName).joined(separator: ", ").nonEmpty ?? "none") + ".")
            }
        }
        if let level = parsed.level.flatMap({ LogLevel(rawValue: $0.lowercased()) }) { query.minLevel = level } else { query.minLevel = .info }
        if let source = parsed.source, !source.isEmpty { query.sources = [source.lowercased()] }
        query.text = parsed.query
        if let minutes = parsed.minutes, minutes > 0 { query.since = Date().addingTimeInterval(-minutes * 60) }
        query.limit = min(max(parsed.limit ?? 60, 1), 300)
        let found = entries(query)
        guard !found.isEmpty else { return (true, "No log lines match.") }
        var text = format(found, appName: appName)
        if text.count > Self.toolCharacterLimit { text = "…\n" + String(text.suffix(Self.toolCharacterLimit)) }
        return (true, text + "\n(file: \(fileURL.path))")
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

extension MiniAppDefinition {
    /// The key logs are filed under: the runtime id (folder name) when the app has one.
    var logKey: String { runtimeID ?? id.uuidString }
}
