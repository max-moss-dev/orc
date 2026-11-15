import AppKit
import ApplicationServices

/// How notifications of other apps (Mail, Slack, Messages…) show while the island is on. Stored as
/// `AppSettings.islandSystemNotices`; nil means `island`.
enum IslandSystemNoticeMode: String, CaseIterable, Identifiable {
    /// Left alone: macOS shows its banners, the island shows nothing.
    case off
    /// In the island only: the macOS banner is read and closed (which also clears it from Notification Center).
    case island
    /// In the island, and the macOS banner stays.
    case both

    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: "Off"
        case .island: "Island"
        case .both: "Island + macOS"
        }
    }
    var help: String {
        switch self {
        case .off: "Other apps' notifications stay macOS banners only"
        case .island: "Other apps' notifications show in the island and their macOS banners close (they leave Notification Center too)"
        case .both: "Other apps' notifications show in the island and as macOS banners"
        }
    }

    @MainActor static func current(in store: AppStore = .shared) -> Self {
        store.settings.islandSystemNotices.flatMap(Self.init(rawValue:)) ?? .island
    }
}

/// Mirrors the banners macOS shows for other apps into the island. macOS gives no API to read another app's
/// notifications, so this reads the banners through Accessibility from the Notification Center process
/// (`com.apple.notificationcenterui`): an AX observer reacts when a banner appears, with a slow poll as a fallback.
/// Needs Accessibility access for Orc; without it nothing happens.
@MainActor
final class SystemNotifications {
    static let shared = SystemNotifications()

    private static let bundleID = "com.apple.notificationcenterui"
    /// What a banner's close action is called (the action list holds localized custom names).
    private static let closeNames = ["Close", "Clear", "Schließen", "Fermer", "Cerrar", "Chiudi", "Sluiten", "Fechar", "Закрыть", "閉じる", "关闭", "關閉", "닫기"]

    private var started = false
    private var pid: pid_t = 0
    private var observer: AXObserver?
    private var pollTimer: Timer?
    private var scanScheduled = false
    /// Banners already taken, by signature, with when they were seen; kept for a while so a banner that lingers or comes
    /// back in the Notification Center list is not shown twice.
    private var seen: [String: Date] = [:]
    /// The first scan after (re)attaching only learns what is already on screen.
    private var primed = false

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
            MainActor.assumeIsolated { SystemNotifications.shared.tick() }
        }
        tick()
    }

    private var active: Bool {
        let store = AppStore.shared
        return IslandSystemNoticeMode.current(in: store) != .off && (store.settings.islandEnabled ?? true)
            && IslandController.shared.isShowing && AXIsProcessTrusted()
    }

    private var loggedTrust: Bool?

    private func tick() {
        let trusted = AXIsProcessTrusted()
        if loggedTrust != trusted {
            loggedTrust = trusted
            AppLog.info(trusted ? "Island: reading other apps' notifications" : "Island: no Accessibility access, other apps' notifications stay macOS banners", source: "island")
        }
        guard active else { detach(); return }
        attachIfNeeded()
        scan()
    }

    // MARK: Observer

    private func attachIfNeeded() {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first else { detach(); return }
        guard app.processIdentifier != pid || observer == nil else { return }
        detach()
        pid = app.processIdentifier
        primed = false
        var created: AXObserver?
        let callback: AXObserverCallback = { _, _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { SystemNotifications.shared.scheduleScan() } }
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let created else { return }
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.5)
        for name in [kAXWindowCreatedNotification, kAXCreatedNotification, kAXLayoutChangedNotification] {
            AXObserverAddNotification(created, element, name as CFString, nil)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
    }

    private func detach() {
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode) }
        observer = nil
        pid = 0
    }

    private func scheduleScan() {
        guard !scanScheduled else { return }
        scanScheduled = true
        // A banner's texts arrive a moment after its window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            MainActor.assumeIsolated {
                SystemNotifications.shared.scanScheduled = false
                if SystemNotifications.shared.active { SystemNotifications.shared.scan() }
            }
        }
    }

    // MARK: Reading banners

    struct Banner {
        var element: AXUIElement
        var app: String
        var title: String
        var body: String
        /// The banner's own buttons (Reply, Mark as read…): the action name AX wants back, and its title.
        var actions: [(raw: String, title: String)]
        var signature: String { "\(app)\u{1}\(title)\u{1}\(body)" }
    }

    private func scan() {
        guard pid != 0 else { return }
        let root = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(root, 0.5)
        var found: [AXUIElement] = []
        collectBanners(root, depth: 0, into: &found)
        let banners = found.compactMap(Self.read)
        if Self.debug, found.isEmpty, Date().timeIntervalSince(lastDump) > 20 {
            var lines: [String] = []
            Self.dump(root, depth: 0, into: &lines)
            if lines.count > 1 { lastDump = Date(); AppLog.info("Notification Center tree:\n" + lines.joined(separator: "\n"), source: "island") }
        }

        let now = Date()
        seen = seen.filter { now.timeIntervalSince($0.value) < 3600 }
        defer { primed = true }
        for banner in banners {
            let isNew = seen[banner.signature] == nil
            seen[banner.signature] = now
            guard isNew, primed, !Self.isOrc(banner.app) else { continue }
            show(banner)
        }
    }

    /// Notification groups: AX subrole `AXNotificationCenterBanner` / `…Alert` (and similar), at any depth.
    private func collectBanners(_ element: AXUIElement, depth: Int, into found: inout [AXUIElement]) {
        guard depth < 12 else { return }
        if let subrole = Self.string(element, kAXSubroleAttribute), subrole.hasPrefix("AXNotificationCenter"),
           !subrole.contains("Stack") {
            found.append(element)
            return
        }
        for child in Self.children(element) { collectBanners(child, depth: depth + 1, into: &found) }
    }

    private static func read(_ element: AXUIElement) -> Banner? {
        var texts: [(id: String?, value: String)] = []
        func walk(_ node: AXUIElement, depth: Int) {
            guard depth < 6 else { return }
            if string(node, kAXRoleAttribute) == kAXStaticTextRole as String,
               let value = string(node, kAXValueAttribute) ?? string(node, kAXDescriptionAttribute), !value.isEmpty {
                texts.append((string(node, kAXIdentifierAttribute), value))
            }
            for child in children(node) { walk(child, depth: depth + 1) }
        }
        walk(element, depth: 0)

        let byID = Dictionary(texts.compactMap { t in t.id.map { ($0, t.value) } }, uniquingKeysWith: { first, _ in first })
        var title = byID["title"] ?? texts.first?.value ?? ""
        var body = [byID["subtitle"], byID["body"]].compactMap { $0 }.joined(separator: " · ")
        if body.isEmpty { body = texts.dropFirst().map(\.value).joined(separator: " · ") }

        // The group's description usually starts with the app's name: "Slack, Anna, See you at 3".
        let description = string(element, kAXDescriptionAttribute) ?? ""
        let parts = description.components(separatedBy: ", ")
        var app = parts.count > 1 && parts[0] != title ? parts[0] : ""
        if app.isEmpty, let named = byID["appName"] ?? byID["app"] { app = named }
        if title.isEmpty { title = app.isEmpty ? description : app }
        guard !title.isEmpty || !body.isEmpty else { return nil }
        if title == body { body = "" }
        return Banner(element: element, app: app, title: title, body: body, actions: customActions(element))
    }

    private static func isOrc(_ app: String) -> Bool {
        let names = [ProcessInfo.processInfo.processName, Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String, "Orc"]
        return names.compactMap { $0 }.contains(app)
    }

    // MARK: Showing

    /// `ORC_DEBUG_NOTICES=1` logs the Notification Center tree when no banner is recognised in it.
    private static let debug = ProcessInfo.processInfo.environment["ORC_DEBUG_NOTICES"] == "1"
    private var lastDump = Date.distantPast

    private static func dump(_ element: AXUIElement, depth: Int, into lines: inout [String]) {
        guard depth < 12, lines.count < 200 else { return }
        var names: CFArray?
        AXUIElementCopyActionNames(element, &names)
        let actions = ((names as? [String]) ?? []).map { $0.replacingOccurrences(of: "\n", with: "|") }
        lines.append(String(repeating: "  ", count: depth) + [string(element, kAXRoleAttribute), string(element, kAXSubroleAttribute),
            string(element, kAXIdentifierAttribute).map { "id=\($0)" }, string(element, kAXDescriptionAttribute).map { "desc=\($0)" },
            string(element, kAXValueAttribute).map { "value=\($0)" }].compactMap { $0 }.joined(separator: " ") + " \(actions)")
        for child in children(element) { dump(child, depth: depth + 1, into: &lines) }
    }

    private func show(_ banner: Banner) {
        AppLog.info("Island: notification from \(banner.app.isEmpty ? "an app" : banner.app), actions \(banner.actions.map(\.title))", source: "island")
        if Self.debug {
            var lines: [String] = []
            Self.dump(banner.element, depth: 0, into: &lines)
            AppLog.info("Banner tree:\n" + lines.joined(separator: "\n"), source: "island")
        }
        let mode = IslandSystemNoticeMode.current()
        let element = banner.element
        let appName = banner.app
        let actions = banner.actions
        let shown = IslandService.shared.notifyExternal(
            title: banner.title, body: banner.body, appName: appName.isEmpty ? nil : appName,
            image: Self.runningApp(named: appName).flatMap(Self.iconDataURL),
            actions: actions.prefix(2).map { .init(id: $0.raw, title: $0.title, icon: nil) },
            perform: { id in
                // The banner's own action when it is still on screen; "open" is its default click.
                let result = AXUIElementPerformAction(element, (id == "open" ? kAXPressAction as String : id) as CFString)
                if result != .success {
                    AppLog.info("Island: banner action \(id == "open" ? "open" : id) failed (\(result.rawValue)); bringing the app forward", source: "island")
                    Self.runningApp(named: appName)?.activate()
                }
            })
        // A banner with buttons of its own (Reply…) stays, so those keep working; the others close into the island.
        guard shown, mode == .island, actions.isEmpty else { return }
        Self.close(element)
    }

    /// The banner's custom actions, named like "Name:Reply\nTarget:0x0\nSelector:(null)"; the close action is left out.
    private static func customActions(_ element: AXUIElement) -> [(raw: String, title: String)] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success, let list = names as? [String] else { return [] }
        return list.compactMap { raw in
            guard raw.hasPrefix("Name:") else { return nil }
            let name = String(raw.dropFirst(5).prefix { $0 != "\n" })
            return closeNames.contains(name) || name.isEmpty ? nil : (raw, name)
        }
    }

    private static func close(_ element: AXUIElement) {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success, let list = names as? [String] else { return }
        // Custom actions read "Name:Close\nTarget:0x0\nSelector:(null)".
        let match = list.first { action in
            let name = action.hasPrefix("Name:") ? String(action.dropFirst(5).prefix { $0 != "\n" }) : action
            return closeNames.contains(name)
        } ?? list.first { $0 == kAXCancelAction as String }
        if let match { AXUIElementPerformAction(element, match as CFString) }
    }

    private static func runningApp(named name: String) -> NSRunningApplication? {
        guard !name.isEmpty else { return nil }
        let apps = NSWorkspace.shared.runningApplications
        return apps.first { $0.localizedName == name } ?? apps.first { $0.localizedName?.localizedCaseInsensitiveContains(name) == true }
    }

    private static var iconCache: [String: String] = [:]

    /// The app's icon as a small PNG data URL, which the island draws in place of a symbol.
    private static func iconDataURL(_ app: NSRunningApplication) -> String? {
        let key = app.bundleIdentifier ?? app.localizedName ?? ""
        if let cached = iconCache[key] { return cached }
        guard let icon = app.icon else { return nil }
        let size = NSSize(width: 64, height: 64)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let url = "data:image/png;base64," + png.base64EncodedString()
        iconCache[key] = url
        return url
    }

    // MARK: AX helpers

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }
}
