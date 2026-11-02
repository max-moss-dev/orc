import Foundation

/// One rate-limit window of a subscription, such as the 5-hour or the weekly limit.
struct UsageWindow: Codable, Equatable {
    var label: String
    /// 0…100
    var percent: Double
    var resetsAt: Date
}

struct UsageSnapshot: Codable, Equatable {
    var windows: [UsageWindow]
    var updatedAt: Date

    /// The most used window, which is what the small indicator shows.
    var peak: Double { windows.map(\.percent).max() ?? 0 }
}

/// What the chat engines report about the user's plan limits. Claude Code sends a `rate_limit_event` with every
/// reply; Codex writes its limits into the session files it keeps under `~/.codex/sessions`.
@MainActor
final class UsageLimits: ObservableObject {
    static let shared = UsageLimits()
    private static let storageKey = "OrcUsageLimits"

    @Published private(set) var snapshots: [String: UsageSnapshot] = [:]

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode([String: UsageSnapshot].self, from: data) { snapshots = saved }
    }

    func snapshot(for engine: WorkerKind) -> UsageSnapshot? { snapshots[engine.rawValue] }

    func record(_ snapshot: UsageSnapshot, for engine: WorkerKind) {
        if let old = snapshots[engine.rawValue], old.windows == snapshot.windows {
            // Nothing changed, but a newer check still means the numbers are current.
            guard snapshot.updatedAt > old.updatedAt else { return }
        }
        snapshots[engine.rawValue] = snapshot
        if let data = try? JSONEncoder().encode(snapshots) { UserDefaults.standard.set(data, forKey: Self.storageKey) }
    }

    /// Codex: reads the newest limits out of its session files. Cheap, so it runs whenever the menu opens.
    func refreshCodex() async {
        let found = await Task.detached { Self.latestCodexSnapshot() }.value
        if let found { record(found, for: .codex) }
    }

    private var claudeRefreshing = false
    private var claudeCheckedAt = Date.distantPast

    /// Claude Code: `claude -p /usage` prints the plan limits without calling a model (about 4 seconds). The `rate_limit_event` of a reply
    /// only arrives with a reply, so without this the panel would show the numbers of the last one, however old. Throttled like Antigravity's.
    func refreshClaude(force: Bool = false) async {
        guard !claudeRefreshing, force || Date().timeIntervalSince(claudeCheckedAt) > 20,
              let executable = WorkerKind.claude.chatExecutable else { return }
        claudeRefreshing = true
        defer { claudeRefreshing = false; claudeCheckedAt = Date() }
        let output = await Task.detached { Self.runClaudeUsage(executable) }.value
        let windows = Self.parseClaudeUsage(output ?? "")
        if !windows.isEmpty { record(UsageSnapshot(windows: windows, updatedAt: Date()), for: .claude) }
    }

    nonisolated private static func runClaudeUsage(_ executable: String) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-p", "/usage", "--output-format", "text"]
        process.environment = CLIEnvironment.build(forExecutableAtPath: executable)
        process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { if process.isRunning { process.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    private var antigravityRefreshing = false
    private var antigravityCheckedAt = Date.distantPast

    /// Antigravity: `agy -p /usage` prints its limits as a table without calling a model (about 2 seconds), so the check is
    /// throttled to once every 20 seconds unless `force` is set (after a reply, which spent some of the limit).
    func refreshAntigravity(force: Bool = false) async {
        guard !antigravityRefreshing, force || Date().timeIntervalSince(antigravityCheckedAt) > 20,
              let executable = WorkerKind.antigravity.chatExecutable else { return }
        antigravityRefreshing = true
        defer { antigravityRefreshing = false; antigravityCheckedAt = Date() }
        let output = await Task.detached { Self.runAntigravityUsage(executable) }.value
        let windows = Self.parseAntigravity(output ?? "")
        if !windows.isEmpty { record(UsageSnapshot(windows: windows, updatedAt: Date()), for: .antigravity) }
    }

    nonisolated private static func runAntigravityUsage(_ executable: String) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-p", "/usage", "--output-format", "text", "--print-timeout", "20s"]
        process.environment = CLIEnvironment.build(forExecutableAtPath: executable)
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        DispatchQueue.global().asyncAfter(deadline: .now() + 25) { if process.isRunning { process.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    /// The limits that apply to the model in use, so the panel shows two bars like the other engines instead of every limit the
    /// plan has. Antigravity pools its models in groups ("Gemini models", "Claude and GPT models") and gives some models a limit
    /// of their own ("Gemini 4 Argon"); the group's windows come first, the model's own after them. Other engines keep all windows.
    nonisolated static func windows(_ snapshot: UsageSnapshot?, for engine: WorkerKind, model: String) -> (group: String?, windows: [UsageWindow]) {
        guard let snapshot else { return (nil, []) }
        guard engine == .antigravity else { return (nil, snapshot.windows) }
        let id = model.lowercased()
        let group = id.hasPrefix("gemini") ? "Gemini models" : "Claude and GPT models"
        func parts(_ window: UsageWindow) -> (group: String, period: String) {
            let pieces = window.label.components(separatedBy: " · ")
            return (pieces.first ?? "", pieces.dropFirst().joined(separator: " · "))
        }
        func rank(_ window: UsageWindow) -> Int { window.label.contains("5-hour") ? 0 : 1 }
        let ownRows = snapshot.windows.filter { !parts($0).group.hasSuffix(" models") && parts($0).group.lowercased().replacingOccurrences(of: " ", with: "-") == id }
        // A model with a limit of its own (Gemini 4 Argon's weekly one) shows it in place of the group's window of that kind, named
        // by the model's last word so the label stays on one line ("Weekly · Argon"); the group's other windows still apply.
        let ownKinds = Set(ownRows.map { parts($0).period.components(separatedBy: " ").first ?? "" })
        let pooled = snapshot.windows.filter { parts($0).group == group && !ownKinds.contains(parts($0).period.components(separatedBy: " ").first ?? "") }
            .sorted { rank($0) < rank($1) }
            .map { UsageWindow(label: parts($0).period, percent: $0.percent, resetsAt: $0.resetsAt) }
        let own = ownRows.map { row -> UsageWindow in
            let kind = parts(row).period.components(separatedBy: " ").first ?? ""
            return UsageWindow(label: kind + " · " + (parts(row).group.split(separator: " ").last.map(String.init) ?? ""), percent: row.percent, resetsAt: row.resetsAt)
        }
        return (group, pooled + own)
    }

    // MARK: parsing

    /// `agy -p /usage`: one tab-separated line per limit, "<group>\t<limit>\t<percent remaining>\t<reset time>", such as
    /// "Gemini Models\tFive Hour Limit Remaining\t99%\t2026-11-02T01:02:48Z". Shown as how much is used.
    nonisolated static func parseAntigravity(_ text: String) -> [UsageWindow] {
        let formatter = ISO8601DateFormatter()
        var windows: [UsageWindow] = []
        for line in text.split(separator: "\n") {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard columns.count == 4, columns[2].hasSuffix("%"), let remaining = Double(columns[2].dropLast()),
                  let reset = formatter.date(from: columns[3]) else { continue }
            var limit = columns[1].replacingOccurrences(of: " Remaining", with: "")
            if limit.hasPrefix(columns[0] + " ") { limit = String(limit.dropFirst(columns[0].count + 1)) }
            limit = limit.replacingOccurrences(of: "Five Hour", with: "5-hour")
            let period = limit.prefix(1).uppercased() + limit.dropFirst().lowercased()
            let group = columns[0].replacingOccurrences(of: " Models", with: " models")
            windows.append(UsageWindow(label: group + " · " + period, percent: min(100, max(0, 100 - remaining)), resetsAt: reset))
        }
        return windows
    }

    /// `claude -p /usage`: "Current session: 22% used · resets Nov 2 at 1:09pm (Europe/Zagreb)" and "Current week (all models): 4% used · resets
    /// Nov 9 at 12:59am (Europe/Zagreb)", plus a line for each model that has a weekly limit of its own. The reset has no year, and is
    /// only a time when it is within a day.
    nonisolated static func parseClaudeUsage(_ text: String, now: Date = Date()) -> [UsageWindow] {
        guard let regex = try? NSRegularExpression(pattern: #"^Current (session|week)(?: \(([^)]+)\))?: (\d+(?:\.\d+)?)% used · resets (.+?)(?: \(([^)]+)\))?$"#) else { return [] }
        var windows: [UsageWindow] = []
        for line in text.split(separator: "\n") {
            let line = String(line).trimmingCharacters(in: .whitespaces)
            let range = NSRange(line.startIndex..., in: line)
            guard let match = regex.firstMatch(in: line, range: range) else { continue }
            func group(_ i: Int) -> String? { Range(match.range(at: i), in: line).map { String(line[$0]) } }
            guard let kind = group(1), let used = group(3).flatMap(Double.init), let when = group(4),
                  let reset = claudeResetDate(when, zone: group(5), now: now) else { continue }
            let label = kind == "session" ? "5-hour limit" : "Weekly · " + (group(2) ?? "all models")
            windows.append(UsageWindow(label: label, percent: min(100, max(0, used)), resetsAt: reset))
        }
        return windows
    }

    nonisolated private static func claudeResetDate(_ text: String, zone: String?, now: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        let timeZone = zone.flatMap { TimeZone(identifier: $0) } ?? .current
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        let cleaned = text.replacingOccurrences(of: " at ", with: " ")
        for format in ["MMM d h:mma", "MMM d ha"] {
            formatter.dateFormat = format
            guard let parsed = formatter.date(from: cleaned) else { continue }
            var parts = calendar.dateComponents([.month, .day, .hour, .minute], from: parsed)
            parts.year = calendar.component(.year, from: now)
            guard var date = calendar.date(from: parts) else { continue }
            // No year is given: a date long past is next year's.
            if date < now.addingTimeInterval(-180 * 86400), let next = calendar.date(byAdding: .year, value: 1, to: date) { date = next }
            return date
        }
        for format in ["h:mma", "ha"] {
            formatter.dateFormat = format
            guard let parsed = formatter.date(from: cleaned) else { continue }
            let time = calendar.dateComponents([.hour, .minute], from: parsed)
            return calendar.nextDate(after: now.addingTimeInterval(-60), matching: time, matchingPolicy: .nextTime)
        }
        return nil
    }

    nonisolated private static func label(minutes: Int) -> String {
        switch minutes {
        case 300: "5-hour limit"
        case 10080: "Weekly limit"
        case let m where m % 1440 == 0: "\(m / 1440)-day limit"
        case let m where m % 60 == 0: "\(m / 60)-hour limit"
        default: "\(minutes)-minute limit"
        }
    }

    /// `rate_limit_info` of Claude Code's `rate_limit_event`: `unifiedWindows` holds `five_hour`, `seven_day` and model-specific windows.
    nonisolated static func parseClaude(_ info: [String: Any]) -> [UsageWindow] {
        guard let windows = info["unifiedWindows"] as? [String: Any] else { return [] }
        func label(_ key: String) -> String {
            switch key {
            case "five_hour": "5-hour limit"
            case "seven_day": "Weekly · all models"
            case "seven_day_opus": "Weekly · Opus"
            case "seven_day_sonnet": "Weekly · Sonnet"
            default: key.replacingOccurrences(of: "_", with: " ").capitalized
            }
        }
        let order = ["five_hour", "seven_day"]
        return windows.keys.sorted { (order.firstIndex(of: $0) ?? 99, $0) < (order.firstIndex(of: $1) ?? 99, $1) }.compactMap { key in
            guard let window = windows[key] as? [String: Any],
                  let utilization = (window["utilization"] as? NSNumber)?.doubleValue,
                  let reset = (window["resetsAt"] as? NSNumber)?.doubleValue else { return nil }
            return UsageWindow(label: label(key), percent: min(100, max(0, utilization * 100)), resetsAt: Date(timeIntervalSince1970: reset))
        }
    }

    /// `rate_limits` of Codex's `token_count` event: a `primary` (5-hour) and a `secondary` (weekly) window.
    nonisolated static func parseCodex(_ limits: [String: Any]) -> [UsageWindow] {
        ["primary", "secondary"].compactMap { key in
            guard let window = limits[key] as? [String: Any],
                  let used = (window["used_percent"] as? NSNumber)?.doubleValue,
                  let reset = (window["resets_at"] as? NSNumber)?.doubleValue,
                  let minutes = (window["window_minutes"] as? NSNumber)?.intValue else { return nil }
            return UsageWindow(label: label(minutes: minutes), percent: min(100, max(0, used)), resetsAt: Date(timeIntervalSince1970: reset))
        }
    }

    /// The last `rate_limits` found in the newest Codex session files (the tail of each is enough).
    nonisolated static func latestCodexSnapshot(home: URL? = nil, now: Date = Date()) -> UsageSnapshot? {
        let root = (home ?? ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"))
            .appendingPathComponent("sessions")
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        let files = walker.compactMap { $0 as? URL }.filter { $0.lastPathComponent.hasPrefix("rollout-") && $0.pathExtension == "jsonl" }
            .compactMap { url -> (URL, Date)? in
                (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { (url, $0) }
            }
            .sorted { $0.1 > $1.1 }
        for (url, modified) in files.prefix(12) {
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            try? handle.seek(toOffset: size > 400_000 ? size - 400_000 : 0)
            let text = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
            for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
                guard let data = line.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let payload = object["payload"] as? [String: Any],
                      let limits = payload["rate_limits"] as? [String: Any] else { continue }
                let windows = parseCodex(limits)
                // A window that has already reset is back to zero.
                let current = windows.map { $0.resetsAt < now ? UsageWindow(label: $0.label, percent: 0, resetsAt: $0.resetsAt) : $0 }
                if !current.isEmpty { return UsageSnapshot(windows: current, updatedAt: modified) }
            }
        }
        return nil
    }
}
