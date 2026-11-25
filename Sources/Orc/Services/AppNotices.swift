import AppKit
import Foundation

/// One notice: a macOS notification, or a toast inside Orc when macOS will not show Orc's banners.
struct OrcNotice: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var body: String
    /// The app it is about; clicking the notice opens it.
    var appID: UUID?
    var appName: String?
    var status: IslandContent.Status = .information
}

/// The notification centre for Orc: used by apps (`window.orc.notify`) and by Orc itself (an app was created or updated).
@MainActor
final class AppNotices: ObservableObject {
    static let shared = AppNotices(sendSystem: { notice in
        NotificationService.shared.send(title: notice.title, body: notice.body, enabled: AppStore.shared.settings.notificationsEnabled, appID: notice.appID, status: notice.status)
    }, sendIslandFallback: { notice in
        guard AppStore.shared.settings.notificationsEnabled else { return false }
        return IslandService.shared.notify(title: notice.title, body: notice.body, appID: notice.appID, status: notice.status)
    })

    static let maxTitleLength = 120
    static let maxBodyLength = 500
    /// What one app may send in `rateWindow`, so a buggy page cannot flood the screen.
    static let ratePerWindow = 5
    static let rateWindow: TimeInterval = 60
    static let visibleLimit = 4
    static let toastLifetime: TimeInterval = 6

    @Published private(set) var notices: [OrcNotice] = []

    private var sent: [String: [Date]] = [:]
    private let sendSystem: (OrcNotice) -> Void
    private let sendIslandFallback: (OrcNotice) -> Bool
    /// Whether a macOS notification can be shown (allowed in Orc's settings and in System Settings); injectable for tests.
    var systemAvailable: () -> Bool = { AppStore.shared.settings.notificationsEnabled && NotificationService.shared.canShowBanners }
    var log: (String) -> Void = { LogStore.shared.record(.info, source: "host", $0) }

    convenience init(sendSystem: @escaping (OrcNotice) -> Void) {
        self.init(sendSystem: sendSystem, sendIslandFallback: { _ in false })
    }

    private init(sendSystem: @escaping (OrcNotice) -> Void, sendIslandFallback: @escaping (OrcNotice) -> Bool) {
        self.sendSystem = sendSystem
        self.sendIslandFallback = sendIslandFallback
    }

    /// Shows a notice. `fromApp` notices are rate limited per app; returns false when one was dropped for that.
    @discardableResult
    func post(title: String, body: String = "", appID: UUID? = nil, appName: String? = nil, status: IslandContent.Status = .information, fromApp: Bool = false, now: Date = Date()) -> Bool {
        let title = Self.clip(title, Self.maxTitleLength)
        let body = Self.clip(body, Self.maxBodyLength)
        guard !title.isEmpty || !body.isEmpty else { return false }
        if fromApp {
            let key = appID?.uuidString ?? "unknown"
            let recent = (sent[key] ?? []).filter { now.timeIntervalSince($0) < Self.rateWindow }
            guard recent.count < Self.ratePerWindow else { sent[key] = recent; return false }
            sent[key] = recent + [now]
        }
        let notice = OrcNotice(title: title.isEmpty ? (appName ?? "Orc") : title, body: body, appID: appID, appName: appName, status: status)
        log("Notification\(appName.map { " from \($0)" } ?? ""): \(notice.title)\(body.isEmpty ? "" : " – \(body)")")
        // macOS shows it as a banner even while Orc is in front; the toast is only the fallback.
        if systemAvailable() {
            sendSystem(notice)
            return true
        }
        if sendIslandFallback(notice) { return true }
        notices.append(notice)
        if notices.count > Self.visibleLimit { notices.removeFirst(notices.count - Self.visibleLimit) }
        let id = notice.id
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.toastLifetime) { [weak self] in self?.dismiss(id) }
        return true
    }

    func dismiss(_ id: UUID) {
        notices.removeAll { $0.id == id }
    }

    private static func clip(_ text: String, _ limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > limit ? String(trimmed.prefix(limit)) + "…" : trimmed
    }
}
