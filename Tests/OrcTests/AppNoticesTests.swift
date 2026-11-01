import Foundation
import Testing
@testable import Orc

@MainActor
@Suite struct AppNoticesTests {
    /// `native`: whether macOS will show the notification. Without it, notices are toasts inside Orc.
    private func make(native: Bool) -> (AppNotices, () -> [OrcNotice]) {
        var system: [OrcNotice] = []
        let notices = AppNotices { system.append($0) }
        notices.systemAvailable = { native }
        notices.log = { _ in }
        return (notices, { system })
    }

    @Test func fallsBackToAToastWhenMacOSWillNotShowIt() {
        let (notices, system) = make(native: false)
        #expect(notices.post(title: "Done", body: "Timer finished"))
        #expect(notices.notices.map(\.title) == ["Done"])
        #expect(system().isEmpty)
    }

    @Test func sendsAMacOSNotificationWithoutAToast() {
        let (notices, system) = make(native: true)
        let id = UUID()
        notices.post(title: "Notes updated", appID: id, appName: "Notes")
        #expect(system().first?.appID == id)
        #expect(notices.notices.isEmpty)
    }

    @Test func limitsWhatOneAppCanSend() {
        let (notices, _) = make(native: false)
        let app = UUID(), other = UUID(), now = Date()
        for i in 1...AppNotices.ratePerWindow { #expect(notices.post(title: "n\(i)", appID: app, fromApp: true, now: now)) }
        #expect(!notices.post(title: "too many", appID: app, fromApp: true, now: now))
        #expect(notices.post(title: "other app", appID: other, fromApp: true, now: now))
        #expect(notices.post(title: "later", appID: app, fromApp: true, now: now.addingTimeInterval(AppNotices.rateWindow + 1)))
        // Orc's own notices are not limited.
        for _ in 1...10 { #expect(notices.post(title: "host", fromApp: false, now: now)) }
    }

    @Test func clipsTextAndKeepsOnlyTheNewestToasts() {
        let (notices, _) = make(native: false)
        notices.post(title: String(repeating: "t", count: 500), body: String(repeating: "b", count: 2000))
        #expect(notices.notices[0].title.count == AppNotices.maxTitleLength + 1)
        #expect(notices.notices[0].body.count == AppNotices.maxBodyLength + 1)
        #expect(!notices.post(title: "  ", body: " "))
        for i in 1...6 { notices.post(title: "n\(i)") }
        #expect(notices.notices.count == AppNotices.visibleLimit)
        #expect(notices.notices.last?.title == "n6")
    }

    @Test func dismissRemovesTheToast() {
        let (notices, _) = make(native: false)
        notices.post(title: "a")
        notices.dismiss(notices.notices[0].id)
        #expect(notices.notices.isEmpty)
    }
}
