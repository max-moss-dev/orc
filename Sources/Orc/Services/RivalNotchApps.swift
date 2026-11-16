import AppKit
import Foundation

/// Other apps that draw their own panel at the notch, and who gets to draw it.
///
/// NotchApps and Orc are two builds of the same island and honour each other: the owner chosen in either app's menu bar
/// menu is sent to the other (distributed notification), the newest choice wins, and the one that is not the owner keeps
/// running (timers, music, integrations) but draws no notch. Other notch apps (NotchNook, Alcove, ...) cannot be told:
/// choosing one of them as the owner makes this app give way while that app runs.
///
/// Rule: draw unless the owner is another app that is running now. With no owner chosen, or the owner not running, the
/// app that runs draws.
@MainActor
final class RivalNotchApps: ObservableObject {
    static let shared = RivalNotchApps()

    struct Rival: Equatable, Identifiable {
        var id: pid_t
        var name: String
        /// Lowercased: what the owner setting holds.
        var key: String { name.lowercased() }
    }

    /// This app, as the owner setting names it.
    nonisolated static let selfKey = "orc"
    nonisolated static let selfName = "Orc"
    nonisolated static let channel = Notification.Name("app.notchapps.notchOwner")
    /// Who draws when nobody has chosen and both run: NotchApps (Orc gives way).
    nonisolated static let defaultOwner: String? = "notchapps"

    /// Bundle IDs known by name; an app that is not listed is still found by its name.
    nonisolated static let bundleIDs: Set<String> = [
        "lo.cafe.NotchNook", "com.henrikruscon.Alcove", "theboringteam.boringnotch", "app.notchapps.mac",
        "com.mrkai77.Notchmeister", "com.iconfactory.Notchmeister",
    ]
    nonisolated static let names: Set<String> = ["notchnook", "alcove", "boring.notch", "boring notch", "the boring notch", "notchapps", "notchmeister", "notchnest", "notchy"]

    @Published private(set) var running: [Rival] = []
    private var observers: [NSObjectProtocol] = []
    private var store: AppStore { .shared }

    private init() {}

    func start() {
        guard observers.isEmpty else { return }
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // The list can still hold an app that is quitting when its notification arrives: look again a moment later.
                MainActor.assumeIsolated {
                    self?.refresh()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { self?.refresh() } }
                }
            })
        }
        observers.append(DistributedNotificationCenter.default().addObserver(forName: Self.channel, object: nil, queue: .main) { [weak self] note in
            let owner = note.userInfo?["owner"] as? String
            let at = (note.userInfo?["at"] as? NSNumber)?.doubleValue ?? 0
            MainActor.assumeIsolated { self?.received(owner: owner, at: at, from: note.userInfo?["from"] as? String) }
        })
        // Tell a peer that is already running what we know, so both agree after either one starts.
        broadcast()
    }

    func refresh() {
        let me = ProcessInfo.processInfo.processIdentifier
        let found = NSWorkspace.shared.runningApplications.compactMap { app -> Rival? in
            guard !app.isTerminated, app.processIdentifier != me, app.bundleIdentifier != Bundle.main.bundleIdentifier,
                  Self.isRival(bundleID: app.bundleIdentifier, name: app.localizedName) else { return nil }
            return Rival(id: app.processIdentifier, name: app.localizedName ?? app.bundleIdentifier ?? "App")
        }
        if found != running {
            running = found
            // A peer that just started may have missed what we know.
            broadcast()
        }
    }

    // MARK: Owner

    /// Whose notch is drawn: nil until the user chooses.
    var owner: String? { store.settings.islandNotchOwner }

    /// The owner is this app, nobody was chosen, or the chosen one is not running.
    func isYielding(in store: AppStore) -> Bool {
        Self.yields(owner: store.settings.islandNotchOwner, running: running.map(\.name))
    }

    /// Pure rule. The chosen owner counts while it is this app or runs; otherwise the default owner does (NotchApps over
    /// Orc), so two apps never both draw. Give way when the one that counts is another app that runs.
    nonisolated static func yields(owner: String?, running: [String]) -> Bool {
        let running = Set(running.map { $0.lowercased() })
        let chosen = owner?.lowercased().nilIfEmpty
        let counts = chosen.flatMap { $0 == selfKey || running.contains($0) ? $0 : nil } ?? defaultOwner
        guard let counts, counts != selfKey else { return false }
        return running.contains(counts)
    }

    /// Whether `key` is the notch that shows now (this app counts as chosen when nobody else that runs was).
    func isOwner(_ key: String) -> Bool {
        if key == Self.selfKey { return !isYielding(in: store) }
        return (store.settings.islandNotchOwner ?? Self.defaultOwner) == key && isYielding(in: store)
    }

    /// The user chose whose notch shows. Sent to the other apps.
    func choose(_ key: String) {
        var updated = store.settings
        updated.islandNotchOwner = key
        updated.islandNotchOwnerAt = Date().timeIntervalSince1970
        store.settings = updated
        broadcast()
    }

    func takeBack() { choose(Self.selfKey) }

    private func broadcast() {
        guard let owner = store.settings.islandNotchOwner else { return }
        DistributedNotificationCenter.default().postNotificationName(
            Self.channel, object: nil,
            userInfo: ["owner": owner, "at": store.settings.islandNotchOwnerAt ?? 0, "from": Self.selfKey],
            deliverImmediately: true)
    }

    /// A choice from another app: the newest one wins. A peer that is behind gets ours back.
    private func received(owner: String?, at: Double, from: String?) {
        guard from != Self.selfKey, let owner else { return }
        let mine = store.settings.islandNotchOwnerAt ?? 0
        if at > mine {
            var updated = store.settings
            updated.islandNotchOwner = owner
            updated.islandNotchOwnerAt = at
            store.settings = updated
        } else if at < mine {
            broadcast()
        }
    }

    nonisolated static func isRival(bundleID: String?, name: String?) -> Bool {
        if let bundleID, bundleIDs.contains(bundleID) { return true }
        if let name, names.contains(name.lowercased()) { return true }
        return false
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
