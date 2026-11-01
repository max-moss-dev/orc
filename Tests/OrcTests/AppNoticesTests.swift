import Foundation
import Testing
@testable import Orc

@MainActor
@Suite struct AppNoticesTests {
    private func make(foreground: Bool) -> (AppNotices, () -> [OrcNotice]) {
        var system: [OrcNotice] = []
        let notices = AppNotices { system.append($0) }
        notices.isForeground = { foreground }
        return (notices, { system })
    }

    @Test func showsAToastAndSkipsTheSystemBannerWhileOrcIsInFront() {
        let (notices, system) = make(foreground: true)
        #expect(notices.post(title: "Done", body: "Timer finished"))
        #expect(notices.notices.map(\.title) == ["Done"])
        #expect(system().isEmpty)
    }

    @Test func sendsASystemNotificationWhenOrcIsInTheBackground() {
        let (notices, system) = make(foreground: false)
        let id = UUID()
        notices.post(title: "Notes updated", appID: id, appName: "Notes")
        #expect(system().first?.appID == id)
    }

    @Test func limitsWhatOneAppCanSend() {
        let (notices, _) = make(foreground: true)
        let app = UUID(), other = UUID(), now = Date()
        for i in 1...AppNotices.ratePerWindow { #expect(notices.post(title: "n\(i)", appID: app, fromApp: true, now: now)) }
        #expect(!notices.post(title: "too many", appID: app, fromApp: true, now: now))
        #expect(notices.post(title: "other app", appID: other, fromApp: true, now: now))
        #expect(notices.post(title: "later", appID: app, fromApp: true, now: now.addingTimeInterval(AppNotices.rateWindow + 1)))
        // Orc's own notices are not limited.
        for _ in 1...10 { #expect(notices.post(title: "host", fromApp: false, now: now)) }
    }

    @Test func clipsTextAndKeepsOnlyTheNewestToasts() {
        let (notices, _) = make(foreground: true)
        notices.post(title: String(repeating: "t", count: 500), body: String(repeating: "b", count: 2000))
        #expect(notices.notices[0].title.count == AppNotices.maxTitleLength + 1)
        #expect(notices.notices[0].body.count == AppNotices.maxBodyLength + 1)
        #expect(!notices.post(title: "  ", body: " "))
        for i in 1...6 { notices.post(title: "n\(i)") }
        #expect(notices.notices.count == AppNotices.visibleLimit)
        #expect(notices.notices.last?.title == "n6")
    }

    @Test func dismissRemovesTheToast() {
        let (notices, _) = make(foreground: true)
        notices.post(title: "a")
        notices.dismiss(notices.notices[0].id)
        #expect(notices.notices.isEmpty)
    }
}
