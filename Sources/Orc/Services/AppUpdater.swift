import Foundation
import Sparkle

/// Thin wrapper around Sparkle. Stays inactive (`isAvailable == false`) unless the bundle carries
/// both SUFeedURL and SUPublicEDKey, which assemble_bundle only writes once a real key exists.
@MainActor
final class AppUpdater: ObservableObject {
    static let shared = AppUpdater()

    let isAvailable: Bool
    @Published private(set) var canCheck = false
    private let controller: SPUStandardUpdaterController?
    private var observation: NSKeyValueObservation?

    private init() {
        let info = Bundle.main.infoDictionary ?? [:]
        isAvailable = (info["SUFeedURL"] as? String)?.isEmpty == false
            && (info["SUPublicEDKey"] as? String)?.isEmpty == false
        guard isAvailable else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let value = updater.canCheckForUpdates
            Task { @MainActor in self?.canCheck = value }
        }
    }

    var automaticallyChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            objectWillChange.send()
            controller?.updater.automaticallyChecksForUpdates = newValue
        }
    }

    var versionString: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}
