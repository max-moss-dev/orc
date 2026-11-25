import Foundation
import UserNotifications

final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationService()

    /// Whether macOS will show Orc's banners: permission granted and the alert style is not None. Read on the main thread.
    private(set) var canShowBanners = false

    private override init() {
        super.init()
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if let error {
                LogStore.shared.record(.error, source: "host", "Notification permission request failed: \(error.localizedDescription)")
            }
            self.refreshStatus()
        }
    }

    /// Reads what the user allowed in System Settings › Notifications › Orc, and logs it.
    func refreshStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let allowed = [.authorized, .provisional].contains(settings.authorizationStatus) && settings.alertStyle != .none
            LogStore.shared.record(allowed ? .info : .warn, source: "host",
                                   "Notifications: permission \(settings.authorizationStatus.rawValue), alert style \(settings.alertStyle.rawValue)\(allowed ? "" : "; macOS will not show Orc's banners, so Orc shows them inside its window")")
            DispatchQueue.main.async { self.canShowBanners = allowed }
        }
    }

    /// Shows the notification in the island while it is on (and, if the user asked for both, as a macOS banner too);
    /// otherwise as a macOS banner.
    func send(title: String, body: String, enabled: Bool, appID: UUID? = nil, status: IslandContent.Status = .information) {
        guard enabled else { return }
        Task { @MainActor in
            let inIsland = IslandService.shared.notify(title: title, body: body, appID: appID, status: status)
            if inIsland && !(AppStore.shared.settings.islandNotificationsAlsoMacOS ?? false) { return }
            self.post(title: title, body: body, appID: appID)
        }
    }

    private func post(title: String, body: String, appID: UUID?) {

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if let appID { content.userInfo = ["appID": appID.uuidString] }

        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )

        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                LogStore.shared.record(.error, source: "host", "Notification failed: \(error.localizedDescription)")
            }
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// A click on a notification about an app opens that app.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let raw = response.notification.request.content.userInfo["appID"] as? String
        await MainActor.run {
            FloatingPanelController.shared.show(store: AppStore.shared)
            if let raw, let id = UUID(uuidString: raw) { AppStore.shared.requestedMiniAppID = id }
        }
    }
}
