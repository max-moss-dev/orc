import Foundation
import Testing
@testable import Orc

@Suite struct UsageLimitsClaudeTests {
    private let zone = TimeZone(identifier: "Europe/Zagreb")!
    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    @Test func readsTheSessionAndWeeklyLines() {
        let text = """
        You are currently using your subscription to power your Claude Code usage

        Current session: 22% used · resets Nov 2 at 1:09pm (Europe/Zagreb)
        Current week (all models): 4% used · resets Nov 9 at 12:59am (Europe/Zagreb)
        Current week (Opus): 11% used · resets Nov 9 at 1:00am (Europe/Zagreb)

        What's contributing to your usage?
        """
        let windows = UsageLimits.parseClaudeUsage(text, now: date(2026, 11, 2, 11, 40))
        #expect(windows.map(\.label) == ["5-hour limit", "Weekly · all models", "Weekly · Opus"])
        #expect(windows.map(\.percent) == [22, 4, 11])
        #expect(windows[0].resetsAt == date(2026, 11, 2, 13, 9))
        #expect(windows[1].resetsAt == date(2026, 11, 9, 0, 59))
    }

    @Test func aResetWithoutADateIsTheNextOccurrence() {
        let windows = UsageLimits.parseClaudeUsage("Current session: 5% used · resets 1pm (Europe/Zagreb)", now: date(2026, 11, 2, 15, 0))
        #expect(windows.first?.resetsAt == date(2026, 11, 3, 13, 0))
    }

    @Test func aJanuaryResetSeenInDecemberIsNextYear() {
        let windows = UsageLimits.parseClaudeUsage("Current week (all models): 9% used · resets Jan 2 at 1:00am (Europe/Zagreb)", now: date(2026, 12, 30, 10, 0))
        #expect(windows.first?.resetsAt == date(2027, 1, 2, 1, 0))
    }

    @Test func textWithoutLimitsGivesNothing() {
        #expect(UsageLimits.parseClaudeUsage("Not logged in · Please run /login").isEmpty)
    }

    @Test func aNewerCheckOfTheSameNumbersRefreshesTheAge() async {
        let old = Date(timeIntervalSinceNow: -3600)
        let window = UsageWindow(label: "5-hour limit", percent: 20, resetsAt: Date(timeIntervalSinceNow: 3600))
        await MainActor.run {
            let limits = UsageLimits.shared
            limits.record(UsageSnapshot(windows: [window], updatedAt: old), for: .claude)
            limits.record(UsageSnapshot(windows: [window], updatedAt: Date()), for: .claude)
            #expect(limits.snapshot(for: .claude)!.updatedAt > old.addingTimeInterval(60))
        }
    }
}
