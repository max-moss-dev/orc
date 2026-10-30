import Foundation

extension Notification.Name {
    static let orcOpenSettings = Notification.Name("OrcOpenSettings")
}

/// Settings are a tab of the workspace window, not a window of their own. Anything that wants them calls `open()`.
@MainActor
enum OrcSettings {
    /// The settings tab's fixed identity in the tab strip.
    static let tabID = UUID()
    /// Set until a workspace view has taken the request, so it survives the window being created by `open()`.
    static var pending = false

    static func open() {
        pending = true
        FloatingPanelController.shared.show(store: .shared)
        NotificationCenter.default.post(name: .orcOpenSettings, object: nil)
    }
}
