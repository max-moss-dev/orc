import Foundation
import Testing
@testable import Orc

@Suite struct DayTrackerTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
    private let design = DayTrackerLog.Running(source: "notes/main", title: "Design", app: "Notes")

    @Test func untitledThenTaskThenUntitled() {
        var log = DayTrackerLog()
        log.start(now: at(0), running: nil)
        log.follow(nil, now: at(1))
        log.follow(design, now: at(10))
        log.follow(nil, now: at(40))
        log.stop(now: at(45))
        #expect(log.segments.map(\.title) == ["Untitled", "Design", "Untitled"])
        #expect(log.segments.map { $0.length(until: at(45)) } == [600, 1800, 300])
        let day = log.day(containing: at(0), now: at(45))
        #expect(day.total == 2700)
        #expect(day.untitled == 900)
        #expect(!log.isOn)
    }

    @Test func taskThatStartsSwitchesTrackerOn() {
        var log = DayTrackerLog()
        log.follow(design, now: at(0))
        #expect(log.isOn)
        #expect(log.current?.title == "Design")
    }

    @Test func stopSticksWhileTheSameTaskKeepsRunning() {
        var log = DayTrackerLog()
        log.follow(design, now: at(0))
        log.stop(now: at(5))
        log.follow(design, now: at(6))
        #expect(!log.isOn)
        // Another task that starts switches it on again.
        log.follow(.init(source: "notes/main", title: "Review", app: "Notes"), now: at(7))
        #expect(!log.isOn)
        log.follow(nil, now: at(8))
        log.follow(design, now: at(9))
        #expect(log.isOn)
    }

    @Test func taskSwitchedInPlaceOpensNewSegment() {
        var log = DayTrackerLog()
        log.follow(design, now: at(0))
        log.follow(.init(source: "notes/main", title: "Review", app: "Notes"), now: at(10))
        #expect(log.segments.map(\.title) == ["Design", "Review"])
    }

    @Test func blipShorterThanASecondIsDropped() {
        var log = DayTrackerLog()
        log.start(now: at(0), running: nil)
        log.follow(design, now: at(5))
        log.follow(nil, now: at(5).addingTimeInterval(0.4))
        #expect(log.segments.map(\.title) == ["Untitled", "Untitled"])
    }

    @Test func segmentsAcrossMidnightAreSplitByDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let midnight = calendar.startOfDay(for: t0).addingTimeInterval(86_400)
        var log = DayTrackerLog()
        log.start(now: midnight.addingTimeInterval(-600), running: nil)
        log.stop(now: midnight.addingTimeInterval(1200))
        let days = log.days(3, now: midnight.addingTimeInterval(1200), calendar: calendar)
        #expect(days.count == 2)
        #expect(days[0].untitled == 1200)
        #expect(days[1].untitled == 600)
    }

    @Test func formatsHoursAndMinutes() {
        #expect(DayTrackerLog.hm(0) == "0:00")
        #expect(DayTrackerLog.hm(3_725) == "1:02")
    }
}
