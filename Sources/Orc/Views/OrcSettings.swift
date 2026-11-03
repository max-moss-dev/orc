import Foundation

extension Notification.Name {
    static let orcOpenSettings = Notification.Name("OrcOpenSettings")
}

/// Settings are a page of the workspace window's popup, not a window of their own. Anything that wants them calls `open()`.
@MainActor
enum OrcSettings {
    /// Set until a workspace view has taken the request, so it survives the window being created by `open()`.
    static var pending = false

    /// The page to show when the popup takes the request; nil keeps the page it was on (or Chat).
    static var section: SettingsSection?

    static func open(_ section: SettingsSection? = nil) {
        self.section = section
        pending = true
        FloatingPanelController.shared.show(store: .shared)
        NotificationCenter.default.post(name: .orcOpenSettings, object: nil)
    }
}
