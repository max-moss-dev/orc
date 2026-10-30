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
        guard snapshot.windows != snapshots[engine.rawValue]?.windows else { return }
        snapshots[engine.rawValue] = snapshot
        if let data = try? JSONEncoder().encode(snapshots) { UserDefaults.standard.set(data, forKey: Self.storageKey) }
    }

    /// Codex: reads the newest limits out of its session files. Cheap, so it runs whenever the menu opens.
    func refreshCodex() async {
        let found = await Task.detached { Self.latestCodexSnapshot() }.value
        if let found { record(found, for: .codex) }
    }

    // MARK: parsing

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
