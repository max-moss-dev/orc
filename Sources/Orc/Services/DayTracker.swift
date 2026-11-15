import AppKit
import Combine
import SwiftUI

/// What a stretch of tracked time went to: a task timer running in the island, or nothing ("Untitled").
struct DayTrackerSegment: Codable, Equatable, Identifiable {
    var start: Date
    /// Nil while the segment is open.
    var end: Date?
    /// The island activity it belonged to (`appID/key`); nil is Untitled.
    var source: String?
    var title: String
    /// The app that ran the timer, for the log.
    var app: String?

    var id: Date { start }
    var isUntitled: Bool { source == nil }
    func length(until now: Date) -> TimeInterval { max(0, (end ?? now).timeIntervalSince(start)) }
}

/// The tracker's record, kept apart from the service so it can be tested: on/off, the open segment and the closed ones.
struct DayTrackerLog: Codable, Equatable {
    /// The task timer that runs now, as the tracker sees it.
    struct Running: Equatable {
        var source: String
        var title: String
        var app: String?
    }

    static let untitled = "Untitled"
    static let keepDays: Double = 120
    /// Switches shorter than this (a task paused and resumed at once) are not kept as their own segment.
    static let minimumSegment: TimeInterval = 1

    /// When the tracker was switched on; nil while it is off.
    var startedAt: Date?
    /// Closed segments, oldest first, then the open one (no `end`) while the tracker runs.
    var segments: [DayTrackerSegment] = []
    /// The timer the tracker last saw running, so only a timer that starts switches the tracker on (not one that keeps
    /// running after the user stopped the tracker).
    var seen: String?

    var isOn: Bool { startedAt != nil }
    var current: DayTrackerSegment? { segments.last.flatMap { $0.end == nil ? $0 : nil } }

    mutating func start(now: Date, running: Running?) {
        guard startedAt == nil else { return }
        startedAt = now
        open(running, now: now)
    }

    mutating func stop(now: Date) {
        closeCurrent(now: now)
        startedAt = nil
    }

    /// Follows the island: a timer that starts switches the tracker on; a change of what runs closes the open segment
    /// and opens the next one. Returns whether anything changed.
    @discardableResult
    mutating func follow(_ running: Running?, now: Date) -> Bool {
        var changed = false
        if running?.source != seen {
            if startedAt == nil, running != nil { startedAt = now }
            seen = running?.source
            changed = true
        }
        guard isOn else { return changed }
        guard let current else { open(running, now: now); return true }
        if current.source != running?.source {
            closeCurrent(now: now)
            open(running, now: now)
            return true
        }
        if let running, current.title != running.title {
            // Same timer, another task (an app that switches its task in place): a new segment.
            closeCurrent(now: now)
            open(running, now: now)
            return true
        }
        return changed
    }

    private mutating func open(_ running: Running?, now: Date) {
        segments.append(DayTrackerSegment(start: now, end: nil, source: running?.source,
                                          title: running?.title ?? Self.untitled, app: running?.app))
    }

    private mutating func closeCurrent(now: Date) {
        guard let last = segments.indices.last, segments[last].end == nil else { return }
        if now.timeIntervalSince(segments[last].start) < Self.minimumSegment { segments.removeLast() }
        else { segments[last].end = now }
    }

    /// Drops what is older than `keepDays`.
    mutating func trim(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.keepDays * 86_400)
        segments.removeAll { ($0.end ?? now) < cutoff }
    }

    /// One day: its segments (cut at midnight), newest first, with the tracked and Untitled totals.
    struct Day: Identifiable, Equatable {
        var start: Date
        var parts: [DayTrackerSegment]
        var total: TimeInterval
        var untitled: TimeInterval
        var id: Date { start }
    }

    func day(containing date: Date, now: Date, calendar: Calendar = .current) -> Day {
        let from = calendar.startOfDay(for: date)
        let to = calendar.date(byAdding: .day, value: 1, to: from) ?? from.addingTimeInterval(86_400)
        var parts: [DayTrackerSegment] = []
        var total: TimeInterval = 0, untitled: TimeInterval = 0
        for segment in segments {
            let a = max(segment.start, from), b = min(segment.end ?? now, to)
            guard b > a else { continue }
            var part = segment
            part.start = a
            part.end = segment.end == nil && b == now ? nil : b
            parts.append(part)
            total += b.timeIntervalSince(a)
            if segment.isUntitled { untitled += b.timeIntervalSince(a) }
        }
        return Day(start: from, parts: parts.reversed(), total: total, untitled: untitled)
    }

    /// The last `count` days that have tracked time, newest first.
    func days(_ count: Int, now: Date, calendar: Calendar = .current) -> [Day] {
        let today = calendar.startOfDay(for: now)
        return (0..<count).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let day = day(containing: date, now: now, calendar: calendar)
            return day.parts.isEmpty ? nil : day
        }
    }

    static func hm(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(0, seconds)) / 60
        return "\(minutes / 60):" + String(format: "%02d", minutes % 60)
    }
}

/// The day tracker in the Mac island: once on, its time runs all day. It follows the task timers apps run in the
/// island (a Notes to-do, a Productive timer, anything that sends `startedAt` or `playing: true`), and time with no task timer running is
/// "Untitled". While a task runs, the task's own row is the one on show; the tracker shows its own row only for
/// Untitled time, so the island never has two clocks running side by side. The log (per day, every segment with
/// start and end) is in the Time log window.
@MainActor
final class DayTracker: ObservableObject {
    static let shared = DayTracker()
    /// The tracker's own activities in the island, like Orc's notices (`IslandService.noticesID`).
    static let sourceID = UUID(uuidString: "0BC0B1A5-0000-4000-8000-000000000002")!

    @Published private(set) var log: DayTrackerLog
    private let fileURL: URL
    private var cancellables: Set<AnyCancellable> = []
    private var published: IslandContent?
    private var minuteTimer: Timer?
    private var logWindow: NSWindow?

    private init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OrcPM", isDirectory: true)
        fileURL = folder.appendingPathComponent("DayTracker.json")
        log = (try? JSONDecoder().decode(DayTrackerLog.self, from: Data(contentsOf: fileURL))) ?? DayTrackerLog()
    }

    func start() {
        guard cancellables.isEmpty else { return }
        IslandService.shared.$activities
            .receive(on: RunLoop.main)
            .sink { [weak self] activities in self?.follow(activities) }
            .store(in: &cancellables)
        // The Untitled row's subtitle carries today's totals: refresh it every half minute.
        minuteTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in DayTracker.shared.publish() }
        }
        follow(IslandService.shared.activities)
    }

    var isOn: Bool { log.isOn }

    func setOn(_ on: Bool) {
        let now = Date()
        if on { log.start(now: now, running: Self.running(in: IslandService.shared.activities)) }
        else { log.stop(now: now) }
        AppLog.info(on ? "Day tracker started" : "Day tracker stopped", source: "island")
        save()
        publish()
    }

    // MARK: Following the island

    /// The task timer running now: the newest live activity of a mini app that counts time up (`startedAt`) or says it
    /// runs (`playing: true`, as Notes does for a to-do whose timer runs). Paused ones, playback, waiting items, outside
    /// programs (Claude Code) and Orc's own rows do not count.
    static func running(in activities: [IslandService.Activity]) -> DayTrackerLog.Running? {
        let store = AppStore.shared
        guard let activity = activities.first(where: { activity in
            activity.appID != sourceID && activity.appID != IslandService.noticesID
                && !IslandIngress.shared.handles(activity.appID)
                && !activity.waits && activity.content.level != .ambient && activity.content.style != .media
                && activity.content.playing != false
                && (activity.content.startedAt != nil || activity.content.playing == true)
        }) else { return nil }
        let app = store.miniApp(with: activity.appID)
        let title = activity.content.title.isEmpty ? (app?.name ?? "Task") : activity.content.title
        return .init(source: activity.id, title: title, app: app?.name)
    }

    private func follow(_ activities: [IslandService.Activity]) {
        if log.follow(Self.running(in: activities), now: Date()) { save() }
        publish()
    }

    // MARK: The island row

    /// Shows the Untitled row while the tracker runs with no task timer; a running task shows in its own row.
    func publish() {
        let island = IslandService.shared
        guard log.isOn, let current = log.current, current.isUntitled else {
            if published != nil { published = nil; island.end(appID: Self.sourceID) }
            return
        }
        let now = Date()
        let today = log.day(containing: now, now: now)
        var content = IslandContent(icon: "clock", title: DayTrackerLog.untitled,
                                    subtitle: "Day \(DayTrackerLog.hm(today.total)) · untitled today \(DayTrackerLog.hm(today.untitled))",
                                    tint: "#FFB45C",
                                    actions: [.init(id: "log", title: "Time log", icon: "list.bullet.rectangle"),
                                              .init(id: "stop", title: "Stop tracker", icon: "stop.fill")])
        content.startedAt = current.start
        guard content != published else { return }
        published = content
        island.update(appID: Self.sourceID, content: content)
    }

    /// A button on the tracker's row.
    func perform(_ actionID: String?) {
        switch actionID {
        case "stop": setOn(false)
        case "log": showLog()
        default: break
        }
    }

    // MARK: Storage

    private func save() {
        log.trim(now: Date())
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(log)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            AppLog.error("Could not save the day tracker: \(error.localizedDescription)", source: "island")
        }
    }

    // MARK: Time log window

    func showLog() {
        if IslandService.shared.isOpen { withAnimation(IslandMotion.close) { IslandService.shared.setOpen(false, store: .shared) } }
        if let window = logWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Time log"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: DayTrackerLogView(tracker: self))
        window.center()
        logWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// The Time log: the tracker switch, then per day the tracked and Untitled totals and every segment with its times.
struct DayTrackerLogView: View {
    @ObservedObject var tracker: DayTracker
    @State private var now = Date()
    @State private var untitledOnly = false
    private let tick = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    var body: some View {
        let days = tracker.log.days(30, now: now)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button(tracker.isOn ? "Stop tracker" : "Start tracker") { tracker.setOn(!tracker.isOn); now = Date() }
                    .keyboardShortcut(.defaultAction)
                if let started = tracker.log.startedAt {
                    Text("Running since \(started.formatted(date: .omitted, time: .shortened))")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Off. Starting a task timer switches it on.").foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Untitled only", isOn: $untitledOnly).toggleStyle(.checkbox)
            }
            .padding(14)
            Divider()
            if days.isEmpty {
                Text("Nothing tracked yet. Time with no task timer running is kept as Untitled.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(days) { day in
                        Section {
                            ForEach(day.parts.filter { !untitledOnly || $0.isUntitled }) { part in
                                HStack(spacing: 12) {
                                    Text(range(part)).monospacedDigit().foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(part.title).foregroundStyle(part.isUntitled ? Color.orange : Color.primary).lineLimit(1)
                                        if let app = part.app { Text(app).font(.caption).foregroundStyle(.secondary) }
                                    }
                                    Spacer()
                                    Text(DayTrackerLog.hm(part.length(until: now))).monospacedDigit()
                                }
                            }
                        } header: {
                            HStack {
                                Text(title(day.start)).font(.headline)
                                Spacer()
                                Text("\(DayTrackerLog.hm(day.total)) tracked").foregroundStyle(.secondary)
                                Text("\(DayTrackerLog.hm(day.untitled)) untitled").foregroundStyle(day.untitled > 0 ? Color.orange : Color.secondary)
                            }
                        }
                    }
                }
            }
        }
        .frame(minWidth: 420, minHeight: 320)
        .onReceive(tick) { now = $0 }
    }

    private func range(_ part: DayTrackerSegment) -> String {
        let a = part.start.formatted(date: .omitted, time: .shortened)
        let b = part.end.map { $0.formatted(date: .omitted, time: .shortened) } ?? "now"
        return "\(a) – \(b)"
    }

    private func title(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}
