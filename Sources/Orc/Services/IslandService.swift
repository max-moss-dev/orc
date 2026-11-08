import AppKit
import Combine
import SwiftUI
import WebKit

/// The pages of every app that are running now, per zone, so the host can send them surface events
/// (an island action was clicked, the island opened, another zone of the same app posted a message).
@MainActor
enum SurfacePages {
    private struct Entry { weak var webView: WKWebView?; let appID: UUID; let zone: SurfaceZone }
    private static var entries: [Entry] = []

    static func register(_ webView: WKWebView, appID: UUID, zone: SurfaceZone) {
        entries.removeAll { $0.webView == nil || $0.webView === webView }
        entries.append(Entry(webView: webView, appID: appID, zone: zone))
    }

    /// The app's loaded pages besides the main one, by zone (the island page, for one).
    static func pages(appID: UUID) -> [(zone: SurfaceZone, webView: WKWebView)] {
        entries.compactMap { entry in
            guard entry.appID == appID, entry.zone != .main, let webView = entry.webView else { return nil }
            return (entry.zone, webView)
        }
    }

    /// The app's backend restarted on `port`: its pages served by the backend from another port load the same page from
    /// the new one, so they reach the running backend again.
    static func backendMoved(appID: UUID, port: Int) {
        for entry in entries where entry.appID == appID {
            guard let webView = entry.webView, let url = webView.url, url.scheme == "http", url.host == "127.0.0.1",
                  let old = url.port, old != port,
                  var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { continue }
            components.port = port
            guard let moved = components.url else { continue }
            AppLog.info("Backend moved from port \(old) to \(port); reloading the \(entry.zone.rawValue) page", source: "web",
                        app: AppStore.shared.miniApp(with: appID)?.logKey)
            webView.load(URLRequest(url: moved))
        }
    }

    /// When the app's last page closes (its tab was closed and it has no island page), its island status goes too:
    /// nothing is left to keep it current.
    static func unregister(_ webView: WKWebView) {
        let appID = entries.first { $0.webView === webView }?.appID
        entries.removeAll { $0.webView == nil || $0.webView === webView }
        if let appID, !entries.contains(where: { $0.appID == appID }) { IslandService.shared.end(appID: appID) }
    }

    /// Island pages are glanceable status, not documents: text in them is not selectable (inputs and editable text still are).
    static let noSelectScript = """
    (function () {
      var css = '* { -webkit-user-select: none; user-select: none; -webkit-touch-callout: none; } input, textarea, [contenteditable], [contenteditable] * { -webkit-user-select: text; user-select: text; } :focus, :focus-visible { outline: none !important; } ::selection { background: transparent; }';
      function add() { if (document.getElementById('orc-no-select')) return; var s = document.createElement('style'); s.id = 'orc-no-select'; s.textContent = css; (document.head || document.documentElement).appendChild(s); }
      add();
      document.addEventListener('DOMContentLoaded', add);
    })();
    """

    /// WebKit slows a hidden page's timers to about one tick in two seconds, whatever the host allows. This script
    /// remembers the page's `setInterval` callbacks so the host can run the due ones while the page is hidden
    /// (`tickHidden`); a callback never runs twice within its own interval.
    static let timerScript = """
    (function () {
      if (window.__orcTick) return;
      var real = window.setInterval.bind(window), realClear = window.clearInterval.bind(window), table = new Map();
      window.setInterval = function (fn, ms) {
        var args = Array.prototype.slice.call(arguments, 2);
        if (typeof fn !== 'function') return real.apply(window, arguments);
        var entry = { fn: fn, args: args, delay: Math.max(Number(ms) || 0, 4), last: performance.now() };
        var id = real(function () { entry.last = performance.now(); fn.apply(window, args); }, entry.delay);
        table.set(id, entry);
        return id;
      };
      window.clearInterval = function (id) { table.delete(id); realClear(id); };
      window.__orcTick = function () {
        var now = performance.now();
        table.forEach(function (e) {
          if (e.delay >= 500 && now - e.last >= e.delay - 30) {
            e.last = now;
            try { e.fn.apply(window, e.args); } catch (error) { console.error(error); }
          }
        });
      };
    })();
    """

    /// Runs the due interval callbacks of the given apps' pages that sit in a hidden or minimised window.
    static func tickHidden(appIDs: Set<UUID>) {
        for entry in entries where appIDs.contains(entry.appID) {
            guard let webView = entry.webView else { continue }
            let shown = webView.window.map { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) } ?? false
            if !shown { webView.evaluateJavaScript("window.__orcTick && window.__orcTick()", completionHandler: nil) }
        }
    }

    /// Calls `window.orc._surfaceEvent(event)` in the app's pages: all zones or one, skipping the pages of `exceptZone`.
    static func emit(appID: UUID, zone: SurfaceZone? = nil, exceptZone: SurfaceZone? = nil, type: String, data: [String: Any] = [:]) {
        let event: [String: Any] = ["type": type, "data": data]
        guard let json = try? JSONSerialization.data(withJSONObject: event), let text = String(data: json, encoding: .utf8) else { return }
        for entry in entries where entry.appID == appID && (zone == nil || entry.zone == zone) && entry.zone != exceptZone {
            guard let webView = entry.webView else { continue }
            webView.evaluateJavaScript("window.orc && window.orc._surfaceEvent && window.orc._surfaceEvent(\(text))", completionHandler: nil)
        }
    }
}

/// Where the island sits: the notch of the built-in display, or a pill at the top centre of a screen without one.
struct IslandGeometry: Equatable {
    var screenFrame: NSRect
    var notch: CGSize
    var hasNotch: Bool
    /// Sideways shift of the pill on a screen without a notch.
    var offsetX: CGFloat = 0

    static let earWidth: CGFloat = 76
    static let openWidth: CGFloat = 480
    static let windowWidth: CGFloat = 640
    static let maxBodyHeight: CGFloat = 360
    /// The settings view inside the open island.
    static let settingsHeight: CGFloat = 196
    static let defaultPageHeight: CGFloat = 150

    /// Display names for the settings picker.
    @MainActor static var displayNames: [String] { NSScreen.screens.map(\.localizedName) }

    @MainActor static func current(display: String? = nil, offsetX: Double? = nil) -> IslandGeometry {
        let screen: NSScreen?
        switch display {
        case nil: screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens.first
        case "main": screen = NSScreen.main ?? NSScreen.screens.first
        case let name?: screen = NSScreen.screens.first { $0.localizedName == name } ?? NSScreen.main ?? NSScreen.screens.first
        }
        if let screen, screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let width = screen.frame.width - left.width - right.width
            return IslandGeometry(screenFrame: screen.frame, notch: CGSize(width: width, height: screen.safeAreaInsets.top), hasNotch: true)
        }
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let menuBar = max(24, frame.maxY - (screen?.visibleFrame.maxY ?? frame.maxY - 24))
        return IslandGeometry(screenFrame: frame, notch: CGSize(width: 190, height: menuBar), hasNotch: false, offsetX: CGFloat(offsetX ?? 0))
    }

    var windowFrame: NSRect {
        let height = notch.height + Self.maxBodyHeight + 24
        return NSRect(x: (screenFrame.midX + offsetX - Self.windowWidth / 2).rounded(), y: screenFrame.maxY - height, width: Self.windowWidth, height: height)
    }

    /// The island's frame on screen for a size, hanging from the top centre.
    func screenRect(for size: CGSize) -> NSRect {
        NSRect(x: screenFrame.midX + offsetX - size.width / 2, y: screenFrame.maxY - size.height, width: size.width, height: size.height)
    }
}

/// Island motion, after the iPhone's Dynamic Island: the shape opens on a spring with a small overshoot (it stretches a
/// little past its size and settles), closes on a tighter spring that only just settles, and its content arrives a beat
/// after the shape, sharpening from a slight blur and scale.
enum IslandMotion {
    static let open = OrcMotion.bouncy
    static let close = OrcMotion.snappy
    static let swipe = OrcMotion.smooth
    /// The content follows the shape: a touch later on open, and gone quickly on close so the shape shrinks clean.
    static let contentIn = Animation.spring(response: 0.42, dampingFraction: 0.82).delay(0.05)
    static let contentOut = Animation.easeOut(duration: 0.12)
    static func toggle(_ open: Bool) -> Animation { open ? self.open : close }
    /// How far content sits above its place while the island is closed, so it lowers into view on open.
    static let appearOffset: CGFloat = 10
}

/// Live state of the Mac island: what each app shows, which app is open, and the page heights apps asked for.
@MainActor
final class IslandService: ObservableObject {
    static let shared = IslandService()

    struct Activity: Identifiable, Equatable {
        let appID: UUID
        var content: IslandContent
        var updatedAt: Date
        var id: UUID { appID }
    }

    enum Phase: Equatable { case idle, compact, open }

    /// Newest first; the first one shows in the closed island.
    @Published private(set) var activities: [Activity] = [] {
        didSet { keepAwake(activities.isEmpty == false) }
    }
    /// Held while an island status is live, so macOS does not nap Orc when its window is minimised or covered
    /// and the status timers keep their one-second beat.
    private var napBlocker: NSObjectProtocol?
    private var tickTimer: Timer?
    @Published private(set) var isOpen = false
    @Published var selectedAppID: UUID?
    @Published private(set) var titleFlash = false
    private var flashTask: Task<Void, Never>?
    @Published private(set) var pageHeights: [UUID: CGFloat] = [:]
    @Published private(set) var geometry = IslandGeometry.current(display: AppStore.shared.settings.islandDisplay,
                                                                  offsetX: AppStore.shared.settings.islandOffsetX)
    /// +1 after a swipe to the next app, -1 to the previous one; picks the side the new app slides in from.
    /// While set, the island draws nothing so the menu bar under it can be clicked.
    @Published private(set) var revealUntil: Date?

    private init() {}

    // MARK: Apps

    /// Apps that declare the island zone on the Mac, shown or not.
    func islandCapableApps(in store: AppStore) -> [MiniAppDefinition] {
        store.allMiniApps.filter { $0.runtimeFolderPath != nil && $0.runtimeWebManifest?.surface(.island) != nil }
    }

    /// The island apps the user keeps in the island (all of them unless some were switched off).
    func islandApps(in store: AppStore) -> [MiniAppDefinition] {
        let hidden = Set(store.settings.islandHiddenApps ?? [])
        return islandCapableApps(in: store).filter { !hidden.contains($0.id.uuidString) }
    }

    func isShown(_ appID: UUID, in store: AppStore) -> Bool {
        !(store.settings.islandHiddenApps ?? []).contains(appID.uuidString)
    }

    /// The settings view inside the open island (the gear in its corner), instead of the app.
    @Published var showingSettings = false

    /// The app shown when the island opens: the one picked, else the newest activity, else the first island app.
    func displayedApp(in store: AppStore) -> MiniAppDefinition? {
        let apps = islandApps(in: store)
        if let id = selectedAppID, let app = apps.first(where: { $0.id == id }) { return app }
        if let id = activities.first?.appID, let app = apps.first(where: { $0.id == id }) { return app }
        return apps.first
    }

    func activity(for appID: UUID) -> Activity? { activities.first { $0.appID == appID } }

    /// What the closed island shows: the status of the app the island was closed on, and nothing when that app has
    /// sent none (the island hides) rather than another app's status. Before any app was picked, the newest activity.
    var compactActivity: Activity? {
        guard let id = selectedAppID else { return activities.first }
        return activity(for: id)
    }

    // MARK: Bridge

    func update(_ app: MiniAppDefinition, content: IslandContent) {
        // An app switched off for the island keeps running, but its status stays out.
        guard isShown(app.id, in: AppStore.shared) else { return }
        if activity(for: app.id)?.content.title != content.title { flashTitle() }
        var activity = Activity(appID: app.id, content: content, updatedAt: Date())
        if let index = activities.firstIndex(where: { $0.appID == app.id }) {
            // A changed value does not move the app to the front; only a new activity does.
            activity.updatedAt = activities[index].updatedAt
            activities[index] = activity
        } else {
            activities.insert(activity, at: 0)
        }
    }

    private func keepAwake(_ needed: Bool) {
        if needed, napBlocker == nil {
            napBlocker = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Live island status")
            tickTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    SurfacePages.tickHidden(appIDs: Set(self.activities.map(\.appID)))
                }
            }
        } else if !needed, let blocker = napBlocker {
            ProcessInfo.processInfo.endActivity(blocker)
            napBlocker = nil
            tickTimer?.invalidate()
            tickTimer = nil
        }
    }

    /// Shows the title in the closed island for a moment (the "briefly" mode) when it appears or changes.
    private func flashTitle() {
        titleFlash = true
        flashTask?.cancel()
        flashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            self?.titleFlash = false
        }
    }

    func end(_ app: MiniAppDefinition) { end(appID: app.id) }

    func end(appID: UUID) {
        if activities.contains(where: { $0.appID == appID }) { activities.removeAll { $0.appID == appID } }
    }

    func resize(_ app: MiniAppDefinition, height: CGFloat) {
        pageHeights[app.id] = min(max(height.rounded(), 60), IslandGeometry.maxBodyHeight)
    }

    /// Drops activities of apps that were deleted or no longer declare the island.
    func prune(in store: AppStore) {
        let ids = Set(islandApps(in: store).map(\.id))
        if activities.contains(where: { !ids.contains($0.appID) }) { activities.removeAll { !ids.contains($0.appID) } }
        if let id = selectedAppID, !ids.contains(id) { selectedAppID = nil }
    }

    func sendAction(_ action: IslandContent.Action, to appID: UUID, store: AppStore) {
        guard action.opens else {
            SurfacePages.emit(appID: appID, type: "action", data: ["zone": SurfaceZone.island.rawValue, "id": action.id])
            return
        }
        withAnimation(IslandMotion.close) { setOpen(false, store: store) }
        openApp(appID, store: store)
        // The tab is in front by now, so the page can move focus to the item the action is about.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            SurfacePages.emit(appID: appID, type: "action", data: ["zone": SurfaceZone.island.rawValue, "id": action.id])
        }
    }

    /// Brings the Orc window forward with the app's tab selected (`orc.app.open()` and actions with `open: true`).
    func openApp(_ appID: UUID, store: AppStore) {
        FloatingPanelController.shared.show(store: store)
        store.requestedMiniAppID = appID
    }

    /// Double-click on the island: brings the app forward, or minimises the Orc window when it is already in front.
    func toggleApp(_ appID: UUID, store: AppStore) {
        if FloatingPanelController.shared.isFrontmost { FloatingPanelController.shared.minimize() }
        else { openApp(appID, store: store) }
    }

    // MARK: Layout

    func phase(in store: AppStore) -> Phase {
        if isRevealing { return .idle }
        if isOpen && (displayedApp(in: store) != nil || showingSettings) { return .open }
        return compactActivity == nil ? .idle : .compact
    }

    func bodyHeight(for app: MiniAppDefinition?) -> CGFloat {
        guard let app else { return 0 }
        if app.runtimeWebManifest?.entry(for: .island) != nil { return pageHeights[app.id] ?? IslandGeometry.defaultPageHeight }
        let content = activity(for: app.id)?.content
        return 64 + (content?.progress != nil ? 12 : 0) + (content?.actions.isEmpty == false ? 36 : 0)
    }

    func openMode(in store: AppStore) -> IslandOpenMode {
        IslandOpenMode(rawValue: store.settings.islandOpenMode ?? "") ?? .delayed
    }

    func titleMode(in store: AppStore) -> IslandTitleMode {
        IslandTitleMode(rawValue: store.settings.islandTitleMode ?? "") ?? .short
    }

    static func textWidth(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// Width the closed island gives the title: the mode's limit, less when the title is shorter; nil when no title shows.
    func earTitleWidth(in store: AppStore) -> CGFloat? {
        guard let title = compactActivity?.content.title, !title.isEmpty else { return nil }
        let mode = titleMode(in: store)
        guard let limit = mode.maxWidth, mode != .flash || titleFlash else { return nil }
        let natural = Self.textWidth(title, .systemFont(ofSize: 12, weight: .semibold))
        return min(limit, natural)
    }

    /// Each ear's width when closed: the icon and the title on the left, the value on the right, whichever needs more.
    func compactEarWidth(in store: AppStore) -> CGFloat {
        guard let content = compactActivity?.content else { return IslandGeometry.earWidth }
        func width(_ text: String, _ font: NSFont) -> CGFloat { Self.textWidth(text, font) }
        let title = earTitleWidth(in: store) ?? 0
        let left = 12 + 13 + (title > 0 ? 6 + title : 0) + 10
        let text = content.trailing.map { width($0, .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)) } ?? 0
        let ring: CGFloat = content.progress != nil ? 14 : 0
        let right = 12 + text + ring + (text > 0 && ring > 0 ? 6 : 0) + 10
        return max(IslandGeometry.earWidth, left, right)
    }

    func size(in store: AppStore) -> CGSize {
        let notch = geometry.notch
        switch phase(in: store) {
        case .idle: return notch
        case .compact: return CGSize(width: notch.width + compactEarWidth(in: store) * 2, height: notch.height)
        case .open:
            return CGSize(width: max(IslandGeometry.openWidth, notch.width + IslandGeometry.earWidth * 2),
                          height: notch.height + (showingSettings ? IslandGeometry.settingsHeight : bodyHeight(for: displayedApp(in: store))))
        }
    }

    /// Moves the open island to the next (+1) or previous (-1) island app. Stops at the first and the last app.
    func step(_ delta: Int, store: AppStore) {
        let apps = islandApps(in: store)
        guard apps.count > 1, let current = displayedApp(in: store),
              let index = apps.firstIndex(where: { $0.id == current.id }),
              apps.indices.contains(index + delta) else { return }
        select(apps[index + delta].id, store: store)
    }

    /// Shows another island app; it slides in from the side it sits on in the list.
    func select(_ appID: UUID, store: AppStore) {
        let apps = islandApps(in: store)
        guard let current = displayedApp(in: store), current.id != appID,
              apps.contains(where: { $0.id == appID }) else { return }
        selectedAppID = appID
        SurfacePages.emit(appID: current.id, type: "close", data: ["zone": SurfaceZone.island.rawValue])
        SurfacePages.emit(appID: appID, type: "open", data: ["zone": SurfaceZone.island.rawValue])
    }

    var isRevealing: Bool { revealUntil.map { $0 > Date() } ?? false }

    /// The menu bar strip the island hides right now: the notch on a notched screen, plus the ears while they show.
    func coveredStrip(in store: AppStore) -> (notch: NSRect?, ears: NSRect?) {
        let notch = geometry.hasNotch ? geometry.screenRect(for: geometry.notch) : nil
        guard IslandController.shared.isShowing, !isRevealing, phase(in: store) != .idle else { return (notch, nil) }
        let width = size(in: store).width
        return (notch, geometry.screenRect(for: CGSize(width: width, height: geometry.notch.height)))
    }

    /// Hides the island for a few seconds so `item` can be clicked, and clicks it when Orc has Accessibility access.
    func reveal(_ item: CoveredMenuBarItem, store: AppStore) {
        let until = Date().addingTimeInterval(6)
        withAnimation(IslandMotion.close) {
            setOpen(false, store: store)
            revealUntil = until
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            _ = CoveredMenuBarItems.press(item)
            try? await Task.sleep(nanoseconds: 5_750_000_000)
            if revealUntil == until { withAnimation(IslandMotion.close) { revealUntil = nil } }
        }
    }

    /// The full view is kept open, whatever the pointer does, until the pin is taken off.
    @Published private(set) var pinned = false

    func setPinned(_ value: Bool, store: AppStore) {
        guard value != pinned else { return }
        if value && displayedApp(in: store) == nil { return }
        pinned = value
        if value { setOpen(true, store: store) } else { IslandController.shared.closeIfOutside(store: store) }
    }

    /// The pin ends when there is nothing left to show.
    func dropPinIfEmpty(store: AppStore) {
        if pinned && displayedApp(in: store) == nil { pinned = false }
    }

    func setOpen(_ open: Bool, store: AppStore) {
        guard open != isOpen else { return }
        if open && (displayedApp(in: store) == nil || isRevealing) { return }
        isOpen = open
        if !open { showingSettings = false }
        if let app = displayedApp(in: store) {
            // The app seen last stays in the closed island (see `compactActivity`) and opens first next time.
            if !open { selectedAppID = app.id }
            SurfacePages.emit(appID: app.id, type: open ? "open" : "close", data: ["zone": SurfaceZone.island.rawValue])
        }
    }

    func refreshGeometry() {
        let settings = AppStore.shared.settings
        let current = IslandGeometry.current(display: settings.islandDisplay, offsetX: settings.islandOffsetX)
        if current != geometry { geometry = current }
    }
}

/// The borderless panel that holds the island. It covers the area the island can grow into and lets clicks through
/// everywhere except the island itself, which it finds by watching the pointer.
final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Becomes the key window as a click arrives, then handles that same click: no click is spent on focusing.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !isKeyWindow { makeKey() }
        super.sendEvent(event)
    }
}

/// The island's content. The first click lands on the control under the pointer: the island opens on hover, so a click
/// that only focused it would feel broken.
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class IslandController {
    static let shared = IslandController()

    private var panel: IslandPanel?
    /// The island is on screen (it may still be only the notch).
    var isShowing: Bool { panel != nil }
    private var monitors: [Any] = []
    private var observers: [AnyCancellable] = []
    private var pendingToggle: Task<Void, Never>?
    private var storeObserver: AnyCancellable?
    /// A menu opened from the island (covered menu bar items) is showing; the pointer is on it, outside the island.
    private var menuOpen = false
    private let service = IslandService.shared

    private init() {}

    /// Starts the island and keeps it in step with the setting and the installed apps.
    func install(store: AppStore) {
        sync(store: store)
        storeObserver = store.$settings.combineLatest(store.$runtimeWebApps)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.sync(store: store) } }
    }

    /// Shows or hides the island to match the setting. Safe to call again whenever settings or apps change.
    func sync(store: AppStore) {
        service.prune(in: store)
        let enabled = store.settings.islandEnabled ?? true
        if enabled, panel == nil { start(store: store) }
        if !enabled, panel != nil { stop() }
        if enabled, let panel {
            service.refreshGeometry()
            if panel.frame != service.geometry.windowFrame { panel.setFrame(service.geometry.windowFrame, display: true) }
        }
    }

    private func start(store: AppStore) {
        service.refreshGeometry()
        let panel = IslandPanel(contentRect: service.geometry.windowFrame,
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        // Above the menu bar, which the island overlaps.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        panel.acceptsMouseMovedEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = IslandHostingView(rootView: IslandView(store: store, service: service))
        panel.orderFrontRegardless()
        self.panel = panel

        let handler: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.pointerMoved(store: store) } }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: handler) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { event in handler(event); return event }) {
            monitors.append(local)
        }
        let outside: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.outsideClick(store: store) } }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: outside) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { event in outside(event); return event }) {
            monitors.append(local)
        }
        if let swipes = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handleScroll(event, store: store) == true ? nil : event }
        }) {
            monitors.append(swipes)
        }
        observers.append(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.menuOpen = true } })
        observers.append(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.menuOpen = false; self?.pointerMoved(store: store) } })
        observers.append(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.service.refreshGeometry()
                    self.panel?.setFrame(self.service.geometry.windowFrame, display: true)
                }
            })
    }

    private func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers = []
        pendingToggle?.cancel()
        service.setOpen(false, store: .shared)
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    private var swipeTravel: CGFloat = 0
    private var swipeFired = false
    private enum SwipeAxis { case horizontal, vertical }
    private var swipeAxis: SwipeAxis?
    private var lastWheelSwitch = Date.distantPast

    /// A sideways two-finger swipe over the open island switches apps, one app per gesture. Mostly vertical scrolls
    /// pass through to the island page. Returns true when the event was used.
    private func handleScroll(_ event: NSEvent, store: AppStore) -> Bool {
        // The settings view scrolls its own rows sideways; swipes there do not switch apps.
        guard let panel, event.window === panel, service.isOpen, !service.showingSettings, service.islandApps(in: store).count > 1 else { return false }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        guard event.hasPreciseScrollingDeltas else {
            // A mouse wheel turned sideways (or with Shift): one app per notch, with a short pause between switches.
            guard abs(dx) > abs(dy), abs(dx) > 0, Date().timeIntervalSince(lastWheelSwitch) > 0.35 else { return false }
            lastWheelSwitch = Date()
            switchApp(dx < 0 ? 1 : -1, store: store)
            return true
        }
        if event.phase == .began || event.phase == .mayBegin {
            swipeTravel = 0
            swipeFired = false
            swipeAxis = nil
        }
        // The momentum after a swipe belongs to that swipe: used if it was sideways, left to the page if not.
        if !event.momentumPhase.isEmpty { return swipeAxis == .horizontal }
        guard event.phase == .began || event.phase == .changed else { return swipeAxis == .horizontal }
        // The first clear movement decides: a mostly vertical gesture scrolls the page to its end.
        if swipeAxis == nil, max(abs(dx), abs(dy)) > 2 { swipeAxis = abs(dx) > abs(dy) * 1.2 ? .horizontal : .vertical }
        guard swipeAxis == .horizontal else { return false }
        // Finger direction, whatever the natural scrolling setting is.
        swipeTravel += event.isDirectionInvertedFromDevice ? dx : -dx
        if !swipeFired, abs(swipeTravel) > 30 {
            swipeFired = true
            // Fingers moving left bring the next app in from the right, like pages.
            switchApp(swipeTravel < 0 ? 1 : -1, store: store)
        }
        return true
    }

    private func switchApp(_ delta: Int, store: AppStore) {
        withAnimation(IslandMotion.swipe) { service.step(delta, store: store) }
    }

    /// The island takes the pointer only over its own shape (or the notch, where hovering opens it).
    /// After the pin comes off: the island closes at once when the pointer is not on it.
    func closeIfOutside(store: AppStore) {
        guard let panel, service.isOpen, !menuOpen else { return }
        let rect = service.geometry.screenRect(for: service.size(in: store)).insetBy(dx: -4, dy: -4)
        guard !rect.contains(NSEvent.mouseLocation) else { return }
        withAnimation(IslandMotion.close) { service.setOpen(false, store: store) }
        panel.ignoresMouseEvents = true
        returnFocus()
    }

    private func pointerMoved(store: AppStore) {
        guard let panel else { return }
        service.dropPinIfEmpty(store: store)
        let size = service.size(in: store)
        let rect = service.geometry.screenRect(for: size).insetBy(dx: -4, dy: -4)
        let inside = rect.contains(NSEvent.mouseLocation)
        let hasContent = service.displayedApp(in: store) != nil && !service.isRevealing
        panel.ignoresMouseEvents = !(inside && hasContent)
        // Hovering, hover effects and the pointer only work in the key window, so the open island takes key status (the
        // app in front stays in front). Moving away gives the keyboard back.
        if inside && hasContent && service.isOpen { takeFocus() }
        if inside && hasContent && !service.isOpen {
            // Click mode opens from the island's own tap; hover modes wait the mode's delay.
            if let delay = service.openMode(in: store).delay(pause: store.settings.islandOpenDelay) { schedule(open: true, after: delay, store: store) }
        } else if !inside && service.isOpen && !menuOpen && (service.pinned || service.openMode(in: store) == .click) {
            // Click mode: opened by a click, so it stays until a click outside (see `outsideClick`); the keyboard goes back.
            pendingToggle?.cancel()
            pendingToggle = nil
            returnFocus()
        } else if !inside && service.isOpen && !menuOpen {
            // Closes the moment the pointer leaves, except while the covered-items menu is open below it.
            pendingToggle?.cancel()
            pendingToggle = nil
            withAnimation(IslandMotion.close) { service.setOpen(false, store: store) }
            panel.ignoresMouseEvents = true
            returnFocus()
        } else {
            pendingToggle?.cancel()
            pendingToggle = nil
        }
    }

    /// Click mode: a click anywhere outside the open island closes it.
    private func outsideClick(store: AppStore) {
        guard let panel, service.isOpen, !menuOpen, !service.pinned, service.openMode(in: store) == .click else { return }
        let rect = service.geometry.screenRect(for: service.size(in: store)).insetBy(dx: -4, dy: -4)
        guard !rect.contains(NSEvent.mouseLocation) else { return }
        pendingToggle?.cancel()
        pendingToggle = nil
        withAnimation(IslandMotion.close) { service.setOpen(false, store: store) }
        panel.ignoresMouseEvents = true
        returnFocus()
    }

    /// The app that was in front when the island took the keyboard, to hand it back.
    private var appBeforeFocus: NSRunningApplication?
    /// Orc's own window that had the keyboard (the chat composer, an app page), when Orc was in front.
    private weak var windowBeforeFocus: NSWindow?

    private func takeFocus() {
        guard let panel, !panel.isKeyWindow else { return }
        if !NSApp.isActive { appBeforeFocus = NSWorkspace.shared.frontmostApplication }
        else if let key = NSApp.keyWindow, key !== panel { windowBeforeFocus = key }
        panel.makeKey()
    }

    /// Hands the keyboard back when the island closes. Without this an island opened over Orc kept it, and typing in
    /// the chat or an app went nowhere until the window was clicked.
    private func returnFocus() {
        defer { appBeforeFocus = nil; windowBeforeFocus = nil }
        guard let panel, panel.isKeyWindow else { return }
        if let app = appBeforeFocus, app.processIdentifier != ProcessInfo.processInfo.processIdentifier { app.activate(options: []) }
        else if let window = windowBeforeFocus, window.isVisible { window.makeKey() }
        else { panel.resignKey() }
    }

    private func schedule(open: Bool, after delay: Double, store: AppStore) {
        guard pendingToggle == nil else { return }
        pendingToggle = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.pendingToggle = nil
            // Still where it was when the timer started?
            let rect = self.service.geometry.screenRect(for: self.service.size(in: store)).insetBy(dx: -4, dy: -4)
            guard rect.contains(NSEvent.mouseLocation) == open else { return }
            withAnimation(IslandMotion.toggle(open)) { self.service.setOpen(open, store: store) }
            self.panel?.ignoresMouseEvents = !open
            if open { self.takeFocus() }
        }
    }
}

/// What opens the island's full view. Leaving the island always closes it at once.
enum IslandOpenMode: String, CaseIterable, Identifiable {
    case hover, delayed, click

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hover: "Hover"
        case .delayed: "Hover, after a pause"
        case .click: "Click"
        }
    }

    var help: String {
        switch self {
        case .hover: "Opens as soon as the pointer rests on the island"
        case .delayed: "Opens when the pointer stays on the island for a moment, so passing over it does nothing"
        case .click: "Opens only when you click the island"
        }
    }

    static let defaultPause = 0.25

    /// Seconds the pointer must rest before the island opens; nil never opens on hover. `pause` is the user's setting.
    func delay(pause: Double?) -> Double? {
        switch self {
        case .hover: 0.08
        case .delayed: pause ?? Self.defaultPause
        case .click: nil
        }
    }
}

/// What the closed island shows of an app's title, beside its icon. The user picks one in Settings → Apps.
enum IslandTitleMode: String, CaseIterable, Identifiable {
    case off, short, long, scroll, flash

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Icon only"
        case .short: "Short"
        case .long: "Long"
        case .scroll: "Scrolling"
        case .flash: "Briefly"
        }
    }

    var help: String {
        switch self {
        case .off: "No title: just the icon and the value"
        case .short: "A short title beside the icon"
        case .long: "As much of the title as fits"
        case .scroll: "A narrow title that scrolls when it is long"
        case .flash: "The title for a moment when something starts or changes, then back to the icon"
        }
    }

    /// The widest the title gets in the closed island; nil shows none.
    var maxWidth: CGFloat? {
        switch self {
        case .off: nil
        case .short: 64
        case .long: 150
        case .scroll: 96
        case .flash: 150
        }
    }
}
