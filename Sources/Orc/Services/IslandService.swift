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

    static let earWidth: CGFloat = 30
    /// Between a mark and its value in the closed island, and between the camera and what sits beside it.
    static let chipSpacing: CGFloat = 8
    static let notchGap: CGFloat = 8
    /// Space between the island's edge and what an ear shows, closed.
    static let earPadding: CGFloat = 11
    /// Cover art beside the camera for `media` activities.
    static let compactArtwork: CGFloat = 22
    static let equalizerBar: CGFloat = 2.5
    static let equalizerGap: CGFloat = 2
    /// Cover art in the open media card, and the card's height (top padding, cover, gap, line, gap, controls, bottom).
    static let mediaArtwork: CGFloat = 64
    static let mediaCardHeight: CGFloat = 8 + 64 + 12 + 14 + 12 + 44 + 10
    static var equalizerWidth: CGFloat { equalizerBar * 5 + equalizerGap * 4 }
    /// The outward curves where the island's top meets the menu bar, like the notch's own shoulders.
    /// Room for the shoulders into the menu bar: 6 closed, growing to this open (see `IslandShape.shoulder`).
    static let flare: CGFloat = 12

    /// The overview: one row per activity, with a line under it for progress.
    static let overviewRow: CGFloat = 44
    static let overviewProgress: CGFloat = 8
    static let overviewSpacing: CGFloat = 6
    static let leadRow: CGFloat = 58
    static let overviewPadding: CGFloat = 6
    static let activeAppsStripHeight: CGFloat = 43
    static let agentTabsHeight: CGFloat = 38
    static let emptyHeight: CGFloat = 42
    static func overviewHeight(_ rows: [IslandContent]) -> CGFloat {
        guard !rows.isEmpty else { return emptyHeight }
        let list = rows.enumerated().reduce(CGFloat(0)) { total, item in
            if item.element.alarm { return total + alarmRow + 4 }
            let row = item.offset == 0 ? leadRow : overviewRow
            return total + row + (item.element.progress == nil ? 0 : overviewProgress)
                + (item.element.expanded ? replyExtra(options: !item.element.replyOptions.isEmpty) : 0)
        }
        return list + overviewSpacing * CGFloat(rows.count - 1) + overviewPadding * 2
    }
    /// An alarm or question row: up to two lines of title, three of text and a row of labelled buttons.
    static let alarmRow: CGFloat = 116
    static let openWidth: CGFloat = 540
    var expandedWidth: CGFloat {
        min(max(Self.openWidth, notch.width + 168), screenFrame.width - Self.flare * 2)
    }

    var availablePageHeight: CGFloat {
        min(Self.maxPageHeight, max(60, screenFrame.height - notch.height - 40))
    }
    /// How far outside the open (or previewing) island the pointer may go before it closes: each side, and below.
    static let keepOpenMargin: CGFloat = 18
    static let keepOpenMarginBelow: CGFloat = 28
    /// The announcement of a process that just started: a little wider and taller than the closed island.
    static let bannerWidth: CGFloat = 326
    static let bannerHeight: CGFloat = 55
    /// The preview: the closed island's row with one line of detail under it.
    static let previewGrow: CGFloat = 10
    /// The launcher: app tiles, four to a row.
    static let launcherColumns = 4
    static let launcherTile: CGFloat = 56
    static func launcherHeight(_ count: Int) -> CGFloat {
        min(maxPageHeight, unclampedLauncherHeight(count))
    }

    static func unclampedLauncherHeight(_ count: Int) -> CGFloat {
        guard count > 0 else { return emptyHeight }
        let rows = (count + launcherColumns - 1) / launcherColumns
        return CGFloat(rows) * launcherTile + CGFloat(rows - 1) * 6 + 10
    }
    static let previewLine: CGFloat = 26
    /// The bar of a system change (volume, brightness) right of the camera.
    static let hudBar: CGFloat = 80
    static let windowWidth: CGFloat = 720
    static let maxPageHeight: CGFloat = 620
    static let idleHandle = CGSize(width: 50, height: 8)
    /// The settings view inside the open island.
    static let settingsHeight: CGFloat = 540
    /// What an open reply adds to its row: the text, the field and, with answers offered, a row of buttons.
    static func replyExtra(options: Bool) -> CGFloat { 236 + (options ? 42 : 0) }
    static let defaultPageHeight: CGFloat = 280
    /// The Library shelf: a header line and two rows of thumbnails (more scroll), see `IslandMediaShelf`.
    static let mediaShelfTile: CGFloat = 76
    static let mediaShelfHeight: CGFloat = 8 + 22 + 8 + mediaShelfTile * 2 + 8 + 14
    static let webPageInset: CGFloat = 12
    static let webPageVerticalInset: CGFloat = 8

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
        let height = notch.height + availablePageHeight + 24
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
    /// Opening grows on a spring with a small overshoot, like the iPhone's Dynamic Island; closing settles without one.
    /// Springs keep their speed when retargeted, so hovering back in while it closes turns it around smoothly.
    static let open = Animation.spring(response: 0.46, dampingFraction: 0.64)
    /// The hover preview grows one line with a softer, still visible bounce.
    static let preview = Animation.spring(response: 0.4, dampingFraction: 0.68)
    static let close = Animation.spring(response: 0.36, dampingFraction: 1)
    /// Between the closed states (ears, preview, HUD): quick, with only a trace of bounce.
    static let state = Animation.spring(response: 0.34, dampingFraction: 0.8)
    static let swipe = Animation.spring(response: 0.34, dampingFraction: 0.88)
    /// The landing pad following a carried file: a soft, slightly bouncy interactive spring.
    static let helipad = Animation.interactiveSpring(response: 0.32, dampingFraction: 0.7, blendDuration: 0.12)
    static let launcherReveal = Animation.timingCurve(0.22, 0.68, 0.25, 1, duration: 0.26)
    /// The content follows the shape: a beat later on open, and gone quickly on close so the shape shrinks clean.
    static let contentIn = Animation.spring(response: 0.4, dampingFraction: 0.86).delay(0.05)
    static let contentOut = Animation.easeOut(duration: 0.12)
    static func toggle(_ open: Bool) -> Animation { open ? self.open : close }
    /// How far content sits above its place while the island is closed, so it lowers into view on open.
    static let appearOffset: CGFloat = 12

    /// The closed island's ears grow sideways out of the camera, sharpening from a blur.
    static let ears: AnyTransition = .modifier(active: Ears(progress: 0), identity: Ears(progress: 1))

    struct Ears: ViewModifier {
        var progress: CGFloat
        func body(content: Content) -> some View {
            content
                .opacity(progress)
                .scaleEffect(x: 0.4 + 0.6 * progress, y: 0.8 + 0.2 * progress, anchor: .center)
                .blur(radius: (1 - progress) * 10)
        }
    }

    /// Rows of the open island arrive one after another, 40 ms apart, lowering from a blur.
    struct Stagger: ViewModifier {
        let index: Int
        let shown: Bool
        func body(content: Content) -> some View {
            content
                .opacity(shown ? 1 : 0)
                .offset(y: shown ? 0 : -8)
                .blur(radius: shown ? 0 : 6)
                .animation(shown ? contentIn.delay(Double(min(index, 6)) * 0.04) : contentOut, value: shown)
        }
    }

    /// A light tap on the trackpad, as the island opens or switches app.
    @MainActor static func tap() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}

/// Live state of the Mac island: what each app shows, which app is open, and the page heights apps asked for.
@MainActor
final class IslandService: ObservableObject {
    static let shared = IslandService()

    struct Activity: Identifiable, Equatable {
        let appID: UUID
        /// The app's own name for it (`id` in `orc.island.update`); "main" for an app with one activity.
        var key: String = "main"
        var content: IslandContent
        var updatedAt: Date
        var id: String { "\(appID.uuidString)/\(key)" }
        var waits: Bool { content.level == .attention }
        var announces: Bool { !content.quiet && content.level != .history }
    }

    /// `banner`: a process just started (or started waiting) and is announced in a larger island for a few seconds, or
    /// the pointer rests on the island (the preview). `hud`: a system change in the notch row itself.
    /// `preview`: the pointer rests on the closed island; it keeps its row and adds one line of detail below.
    /// `helipad`: a media file is carried towards the notch and a landing pad slides out for it.
    enum Phase: Equatable { case idle, compact, hud, preview, banner, open, helipad }

    /// Newest first.
    @Published private(set) var activities: [Activity] = [] {
        didSet { keepAwake(activities.isEmpty == false) }
    }
    /// Held while an island status is live, so macOS does not nap Orc when its window is minimised or covered
    /// and the status timers keep their one-second beat.
    private var napBlocker: NSObjectProtocol?
    private var tickTimer: Timer?
    @Published private(set) var isOpen = false
    @Published var selectedAppID: UUID?
    /// A sideways swipe in progress: the open island's pages follow the fingers, with resistance.
    @Published var dragOffset: CGFloat = 0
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

    /// Whether something of the app that starts waiting may open the island for a moment.
    func mayAnnounce(_ appID: UUID, in store: AppStore) -> Bool {
        !(store.settings.islandQuietApps ?? []).contains(appID.uuidString)
    }

    func isShown(_ appID: UUID, in store: AppStore) -> Bool {
        !(store.settings.islandHiddenApps ?? []).contains(appID.uuidString)
    }

    /// The settings view inside the open island (the gear in its corner), instead of the app.
    @Published var showingSettings = false

    /// The overview row open to read an agent's reply and answer it (`Activity.id`).
    @Published var expandedID: String?

    /// The rows' contents for sizing, with the open row marked.
    func rowContents(_ rows: [Activity]) -> [IslandContent] {
        rows.map { row in
            var content = row.content
            content.expanded = row.id == expandedID && content.fullText != nil
            return content
        }
    }

    func tokenUsageApp(in store: AppStore) -> MiniAppDefinition? {
        islandApps(in: store).first { $0.runtimeID == "token-usage" }
    }

    func isTokenUsagePage(_ page: Page, in store: AppStore) -> Bool {
        guard let id = page.appID else { return false }
        return tokenUsageApp(in: store)?.id == id
    }

    /// Running apps first, with a stable alphabetical order in each group.
    func launcherApps(in store: AppStore) -> [MiniAppDefinition] {
        islandApps(in: store).filter { $0.runtimeID != "token-usage" }.sorted { left, right in
            let leftRunning = activity(for: left.id) != nil
            let rightRunning = activity(for: right.id) != nil
            if leftRunning != rightRunning { return leftRunning }
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }
    }

    func isTracked(_ appID: UUID, in store: AppStore) -> Bool { (store.settings.islandTrackedApps ?? []).contains(appID.uuidString) }

    /// The app shown when the island opens: the one picked, else the newest activity, else the first island app.
    func displayedApp(in store: AppStore) -> MiniAppDefinition? {
        let apps = islandApps(in: store)
        if let id = selectedAppID, let app = apps.first(where: { $0.id == id }) { return app }
        if let id = live.first?.appID, let app = apps.first(where: { $0.id == id }) { return app }
        return apps.first
    }

    /// The app's own status for its page: its newest activity that is not waiting for the user.
    func activity(for appID: UUID) -> Activity? { live.first { $0.appID == appID } }

    /// Activities that wait for the user, newest first: the Waiting page.
    var waiting: [Activity] { activities.filter { $0.waits && !isSuperseded($0) } }

    /// An agent session is one row: its Idle row gives way to anything newer (working, done, waiting), and a "waiting for
    /// your input" row gives way to the session's Done row.
    private func isSuperseded(_ activity: Activity) -> Bool {
        guard IslandIngress.shared.agentSourceIDs.contains(activity.appID),
              let dash = activity.key.firstIndex(of: "-") else { return false }
        let kind = activity.key[..<dash], session = activity.key[activity.key.index(after: dash)...]
        let others: [String]
        switch kind {
        case "idle": others = ["work", "done", "wait", "ask"]
        case "wait": others = ["done"]
        default: return false
        }
        let siblings = Set(others.map { "\($0)-\(session)" })
        return activities.contains { other in other.appID == activity.appID && siblings.contains(other.key) }
    }
    #if DEBUG
    static let sessionPreviewKey = "agent-session-preview"
    #endif

    var sessionActivities: [Activity] {
        let ids = IslandIngress.shared.agentSourceIDs
        return overviewActivities.filter {
            #if DEBUG
            if $0.appID == Self.noticesID && $0.key == Self.sessionPreviewKey { return true }
            #endif
            return ids.contains($0.appID)
        }
    }

    @Published private var sessionTokenCounts: [String: Int] = [:]

    func recordSessionTokenCounts(_ samples: [[String: Any]]) {
        var counts = sessionTokenCounts
        for sample in samples.prefix(300) {
            guard let engine = sample["engine"] as? String, engine == "codex" || engine == "claude",
                  let session = sample["id"] as? String, let id = UUID(uuidString: session),
                  let total = sample["tokens"] as? Int, total >= 0 else { continue }
            counts["\(engine)/\(id.uuidString)"] = total
        }
        if counts.count > 1_000 {
            counts = counts.filter { key, _ in sessionActivities.contains { sessionUsageKey($0) == key } }
        }
        if sessionTokenCounts != counts { sessionTokenCounts = counts }
    }

    func tokenUsageLabel(for activity: Activity) -> String? {
        guard let key = sessionUsageKey(activity), let total = sessionTokenCounts[key] else { return nil }
        return "\(total.formatted(.number.notation(.compactName))) tokens"
    }

    private func sessionUsageKey(_ activity: Activity) -> String? {
        guard let source = IslandIngress.shared.source(activity.appID)?.key,
              source == "codex" || source == "claude-code",
              let separator = activity.key.firstIndex(of: "-"),
              let id = UUID(uuidString: String(activity.key[activity.key.index(after: separator)...])) else { return nil }
        let engine = source == "codex" ? "codex" : "claude"
        return "\(engine)/\(id.uuidString)"
    }

    var hasLitActivity: Bool {
        hasAlarm || live.contains { $0.announces && isInProgress($0) }
    }

    private func isInProgress(_ activity: Activity) -> Bool {
        let content = activity.content
        guard !activity.waits, content.playing != false else { return false }
        return content.playing == true || content.startedAt != nil || content.endsAt != nil
            || (content.progress.map { $0 < 1 } ?? false)
    }

    @Published private(set) var clipboardArrival: Date?
    private var clipboardTask: Task<Void, Never>?

    func showClipboardCue() {
        clipboardArrival = Date()
        clipboardTask?.cancel()
        clipboardTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            self?.clipboardArrival = nil
        }
    }

    @Published private(set) var waveArrival: Date?
    private var waveTask: Task<Void, Never>?
    private var lastWaveAt = Date.distantPast

    private(set) var waveStatus: IslandContent.Status = .information

    private func sendMenuBarWave(status: IslandContent.Status = .information) {
        guard IslandController.shared.isShowing else { return }
        lastWaveAt = Date()
        waveStatus = status
        waveArrival = lastWaveAt
        IslandController.shared.playWaveChime()
        waveTask?.cancel()
        waveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard !Task.isCancelled else { return }
            self?.waveArrival = nil
        }
    }

    /// Running processes on show: not closed by the user, and not paused (`playing: false`, playback or a timer) unless
    /// paused ones are kept.
    private var live: [Activity] { activities.filter { !$0.waits && $0.content.level != .history && isShown($0) && !isSuperseded($0) } }

    private func isShown(_ activity: Activity) -> Bool {
        if activity.waits { return true }
        if closedIDs.contains(activity.id) { return false }
        let keepPaused = AppStore.shared.settings.islandKeepPausedMedia ?? false
        return keepPaused || activity.content.playing != false
    }

    /// Running activities closed with the close button: they stay out of the island, however often the app updates them,
    /// until the app ends them or they turn into something that waits for the user (a warning).
    @Published private var closedIDs: Set<String> = []

    /// The process that holds the closed island. A process that starts takes it only when it is free; one opened in the
    /// island takes it on leaving (`islandMiniFollowsOpened`). When it stops or is closed, the newest other one takes over.
    @Published private var miniID: String?

    /// The app opened last (its tab in Orc, its page in the island, a row or button used in the island). While it runs
    /// something, that is what the closed island shows (`islandMiniFollowsOpened`).
    @Published private var focusAppID: UUID?

    /// Called when the user opens or uses an app; the closed island follows it while it runs something. `explicit` is a
    /// choice made in the island itself (a row, a button, an app's page): it always moves the closed island. Opening an
    /// app's tab in Orc moves it only with Notch: Last opened.
    func focus(_ appID: UUID?, explicit: Bool = false) {
        guard let appID else { return }
        // Opening the app again (in Orc, or in the island) brings back a process of it that was closed.
        unhide(appID)
        let follows = AppStore.shared.settings.islandMiniFollowsOpened ?? true
        guard follows || explicit else { return }
        if follows { focusAppID = appID }
        if let own = activity(for: appID) { miniID = own.id }
    }

    /// The running process in the closed island: the opened app's, else the one holding it, else the newest (ambient
    /// ones only when nothing else runs).
    private var miniActivity: Activity? {
        let follows = AppStore.shared.settings.islandMiniFollowsOpened ?? true
        return (follows ? focusAppID.flatMap { activity(for: $0) } : nil)
            ?? live.first { $0.id == miniID } ?? live.first { $0.content.level != .ambient } ?? live.first
    }

    /// An explicitly selected timer holds the compact notch until it stops or another app is selected.
    @Published private var preferredTimerID: String?

    private var preferredTimer: Activity? {
        live.first { $0.id == preferredTimerID && Self.isRunningTimer($0.content) }
    }

    private static func isRunningTimer(_ content: IslandContent) -> Bool {
        content.playing != false && (content.timer || content.startedAt != nil || content.endsAt.map { $0 > Date() } == true)
    }

    /// Alarms still take precedence while they need an answer.
    var compactActivity: Activity? {
        waiting.first { $0.content.alarm } ?? preferredTimer ?? waiting.first ?? miniActivity
    }

    // MARK: Pages

    /// One page of the open island: the list of everything active, one app, or the launcher.
    enum Page: Hashable {
        case overview
        case app(UUID)
        case launcher
        case sessions

        var appID: UUID? { if case .app(let id) = self { id } else { nil } }
    }

    /// Stable page order for the transitions. Only a selected app joins the navigation.
    func pages(in store: AppStore) -> [Page] {
        var pages: [Page] = [.overview, .launcher]
        let page = displayedPage(in: store)
        if page.appID != nil || page == .sessions { pages.append(page) }
        return pages
    }

    /// The app opened from a row or a launcher tile, shown until the user goes back or the island closes.
    @Published private var route: Page = .overview

    /// Opens an app in the island (a row, a launcher tile): its page or card, where it can be used or started. A process
    /// of it that was closed comes back.
    func launch(_ appID: UUID, activityKey: String? = nil, store: AppStore) {
        unhide(appID)
        let selected = live.first { $0.appID == appID && (activityKey == nil || $0.key == activityKey) }
        preferredTimerID = selected.flatMap { Self.isRunningTimer($0.content) ? $0.id : nil }
        select(.app(appID), store: store)
    }

    /// Brings back the app's processes the user closed (it was opened again, from the launcher or in Orc).
    func unhide(_ appID: UUID) {
        let prefix = appID.uuidString + "/"
        let gone = closedIDs.filter { $0.hasPrefix(prefix) }
        if !gone.isEmpty { closedIDs.subtract(gone) }
    }

    /// Every activity on the overview, in its order: what waits for the user first, then what runs, ambient last.
    var overviewActivities: [Activity] {
        waiting + live.filter { $0.content.level != .ambient }
            + activities.filter { $0.content.level == .history && isShown($0) }
            + live.filter { $0.content.level == .ambient }
    }

    /// The selected app or launcher, with Activity as the default landing page.
    func displayedPage(in store: AppStore) -> Page {
        if let id = route.appID, !islandApps(in: store).contains(where: { $0.id == id }) { return .overview }
        return route
    }

    // MARK: Bridge

    func update(_ app: MiniAppDefinition, key: String = "main", content: IslandContent) {
        // The usage panel supplies details for agent sessions, never its own activity.
        guard app.runtimeID != "token-usage" else { return }
        update(appID: app.id, key: key, content: content)
    }

    /// `appID` is a mini app's id, or an outside source's (`IslandIngress`).
    func update(appID: UUID, key: String = "main", content: IslandContent) {
        // An app switched off for the island keeps running, but its status stays out.
        guard isShown(appID, in: AppStore.shared) else { return }
        // Something of the app is flying into the notch: its status arrives when the flight lands.
        if flightHolds[appID] != nil { heldUpdates[appID, default: []].append((key, content)); return }
        var content = content
        // An outside agent (Claude Code, Codex, …) shows the real icon of its app.
        if content.image == nil, content.style == .status, let source = IslandIngress.shared.source(appID) {
            content.image = AgentIcons.dataURL(key: source.key, name: source.name)
        }
        if content.status == nil, content.level == .attention, key == "done" {
            content.status = .success
        }
        var activity = Activity(appID: appID, key: key, content: content, updatedAt: Date())
        let index = activities.firstIndex { $0.appID == appID && $0.key == key }
        if activity.waits { closedIDs.remove(activity.id) }
        // A process starts when it comes into view: it is new, it starts waiting, or paused playback plays again.
        let wasShown = index.map { isShown(activities[$0]) && activities[$0].waits == activity.waits } ?? false
        let becomesAlarm = content.alarm && !(index.map { activities[$0].content.alarm } ?? false)
        let previous = index.map { activities[$0] }
        let statusChanged = previous.map { $0.content.displayStatus != content.displayStatus } ?? false
        let starts = isShown(activity) && (!wasShown || becomesAlarm || statusChanged)
        let wasRunning = previous.map { isShown($0) && isInProgress($0) } ?? false
        let isRunning = isShown(activity) && isInProgress(activity)
        let startsActivity = starts && content.level != .ambient
        let backgroundStatusChange = previous.map {
            content.level != .ambient && isShown(activity)
                && (!isOpen || displayedPage(in: .shared).appID != appID)
                && !FloatingPanelController.shared.showsMiniApp(appID)
                && $0.content.title != content.title
        } ?? false
        let notifyStatusChange = backgroundStatusChange
            && Date().timeIntervalSince(lastWaveAt) > 4
        if activity.announces, !content.alarm, mayAnnounce(appID, in: .shared),
           (startsActivity || wasRunning != isRunning || notifyStatusChange) {
            sendMenuBarWave(status: content.displayStatus)
        }
        if let index, !starts {
            // A changed value does not move the process to the front; only starting does.
            activity.updatedAt = activities[index].updatedAt
            activities[index] = activity
            if activity.id == preferredTimerID, !Self.isRunningTimer(activity.content) { preferredTimerID = nil }
            if !content.alarm, notifyStatusChange, mayAnnounce(appID, in: .shared) { announce(activity) }
            settleAlarm()
            return
        }
        // The closed island keeps the process it holds; a process that starts takes it only when it is free.
        if !activity.waits, content.level != .history { miniID = miniActivity?.id ?? activity.id }
        if let index { activities.remove(at: index) }
        activities.insert(activity, at: 0)
        if starts, activity.content.alarm { raiseAlarm() }
        else if starts, mayAnnounce(appID, in: AppStore.shared) { announce(activity) }
        settleAlarm()
    }

    // MARK: Alarms

    /// An alarm is live: the island glows while one is.
    var hasAlarm: Bool { activities.contains { $0.content.alarm && isShown($0) } }
    /// The island was opened and pinned by an alarm, so it lets go once no alarm is left.
    private var alarmPinned = false

    private func raiseAlarm() {
        let store = AppStore.shared
        AppLog.info("Island alarm raised", source: "island")
        // Right after launch the island may not be on screen yet: try again shortly while the alarm is still up.
        guard IslandController.shared.isShowing else {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if let self, self.hasAlarm, !self.isOpen { self.raiseAlarm() }
            }
            return
        }
        stopAnnouncing()
        showingSettings = false
        alarmPinned = !pinned || alarmPinned
        withAnimation(IslandMotion.open) {
            if isOpen { select(.overview, store: store) }
            setPinned(true, store: store)
            if !isOpen { setOpen(true, store: store, at: .overview) }
        }
        IslandController.shared.acceptPointer()
        sendMenuBarWave(status: activities.first { $0.content.alarm && isShown($0) }?.content.displayStatus ?? .warning)
        IslandMotion.tap()
    }

    private func settleAlarm() {
        guard alarmPinned, !hasAlarm else { return }
        alarmPinned = false
        withAnimation(IslandMotion.close) { setPinned(false, store: AppStore.shared) }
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

    func end(_ app: MiniAppDefinition) { end(appID: app.id) }

    /// Ends one activity of the app, or all of them when `key` is nil.
    func end(appID: UUID, key: String? = nil, announceStop: Bool = true) {
        if flightHolds[appID] != nil {
            heldUpdates[appID, default: []].removeAll { key == nil || $0.key == key }
            heldEnds[appID, default: []].append(key)
            return
        }
        let matches: (Activity) -> Bool = { $0.appID == appID && (key == nil || $0.key == key) }
        if activities.contains(where: { $0.id == preferredTimerID && matches($0) }) { preferredTimerID = nil }
        let agentSource = IslandIngress.shared.agentSourceIDs.contains(appID)
        let changesStatus = activities.contains {
            matches($0) && isShown($0)
                && $0.announces
                && (!$0.waits && $0.content.level != .ambient || agentSource && $0.key.hasPrefix("wait-"))
        }
        if announceStop, changesStatus, mayAnnounce(appID, in: .shared),
           waveStatus == .information || Date().timeIntervalSince(lastWaveAt) > 0.35 {
            sendMenuBarWave()
        }
        if activities.contains(where: { $0.id == expandedID && matches($0) }) { expandedID = nil }
        if activities.contains(where: matches) { activities.removeAll(where: matches) }
        settleAlarm()
        // A question taken away without an answer does not leave its caller waiting: it falls back to an alert.
        if appID == Self.noticesID {
            for gone in questions.keys where key == nil || gone == key { questions.removeValue(forKey: gone)?.resume(returning: nil) }
        }
        let gone = closedIDs.filter { id in id.hasPrefix(appID.uuidString + "/") && (key == nil || id == "\(appID.uuidString)/\(key!)") }
        if !gone.isEmpty { closedIDs.subtract(gone) }
    }

    /// The close button on an overview row. Something waiting goes away; something running is hidden until it ends or
    /// warns (see `closedIDs`). Either way the app hears it as the action "dismiss".
    func dismiss(_ activity: Activity) {
        if activity.id == preferredTimerID { preferredTimerID = nil }
        if activity.waits { end(appID: activity.appID, key: activity.key) } else { closedIDs.insert(activity.id); settleAlarm() }
        // Closed means gone from the island: its page does not stay open or come back on the next open.
        if route.appID == activity.appID, !activity.waits || self.activity(for: activity.appID) == nil {
            select(appBackPage, store: .shared)
        }
        // Closing what was added with + takes it off the list too, so it does not come straight back.
        if isTracked(activity.appID, in: AppStore.shared) { AppStore.shared.setIslandTracked(activity.appID, tracked: false) }
        if IslandIngress.shared.handles(activity.appID) {
            IslandIngress.shared.action(nil, source: activity.appID, key: activity.key)
            return
        }
        if activity.appID == Self.noticesID { noticeTargets[activity.key] = nil; noticeOpeners[activity.key] = nil; _ = answer(activity.key, with: "dismiss"); return }
        SurfacePages.emit(appID: activity.appID, type: "action",
                          data: ["zone": SurfaceZone.island.rawValue, "id": "dismiss", "activity": activity.key])
    }

    // MARK: Announce

    static let defaultAnnounceSeconds: Double = 3

    /// How long the island stays after the pointer leaves it (and its margin), so slipping out and back keeps it open.
    static let defaultCloseDelay: Double = 0.4
    static func closeDelay(in store: AppStore) -> Double { store.settings.islandCloseDelay ?? defaultCloseDelay }

    func announceSeconds(in store: AppStore) -> Double { store.settings.islandAnnounceSeconds ?? Self.defaultAnnounceSeconds }

    /// The process being announced: the island grows a little to show it, then settles into the closed island.
    @Published private(set) var announcing: String?
    private var announceTask: Task<Void, Never>?

    // MARK: System HUD and notifications

    /// A system change on show (`SystemHUD`), for about a second and a half. It goes before an announcement.
    @Published private(set) var hud: IslandHUD?
    private var hudTask: Task<Void, Never>?

    func showHUD(_ hud: IslandHUD) {
        guard IslandController.shared.isShowing, !isOpen, !isRevealing else { return }
        withAnimation(self.hud == nil ? IslandMotion.open : OrcMotion.snappy) { self.hud = hud }
        hudTask?.cancel()
        hudTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard let self, !Task.isCancelled else { return }
            withAnimation(IslandMotion.close) { self.hud = nil }
        }
    }

    /// Orc's own notifications (a chat reply finished, an app's notice) as things that wait in the island.
    static let noticesID = UUID(uuidString: "0BC0B1A5-0000-4000-8000-000000000001")!
    private var noticeTargets: [String: UUID] = [:]

    /// Shows a notification in the island; false when the island is off, so the caller uses a macOS banner instead.
    func notify(title: String, body: String, appID: UUID?, status: IslandContent.Status = .information) -> Bool {
        let store = AppStore.shared
        guard store.settings.islandEnabled ?? true, IslandController.shared.isShowing else { return false }
        let key = "notice-\(UUID().uuidString)"
        let app = appID.flatMap { id in store.allMiniApps.first { $0.id == id } }
        var content = IslandContent(icon: app.map { $0.icon.isEmpty ? "app.dashed" : $0.icon } ?? "bell.fill", title: title, subtitle: body,
                                    actions: [.init(id: "open", title: "Open", icon: "arrow.up.forward.app")])
        content.level = .attention
        content.status = status
        // A new notice from an app replaces its earlier ones.
        if let appID {
            for old in activities where old.appID == Self.noticesID && questions[old.key] == nil && noticeTargets[old.key] == appID {
                noticeTargets[old.key] = nil
                end(appID: Self.noticesID, key: old.key, announceStop: false)
            }
        }
        noticeTargets[key] = appID
        // Older notices go once there are more than a handful.
        let old = activities.filter { $0.appID == Self.noticesID && questions[$0.key] == nil }.dropFirst(5)
        for notice in old { end(appID: Self.noticesID, key: notice.key) }
        update(appID: Self.noticesID, key: key, content: content)
        return true
    }

    /// What "Open" does on a notice from another app (`SystemNotifications`), by notice key.
    private var noticeOpeners: [String: (String) -> Void] = [:]

    /// Shows another app's notification (read from its macOS banner) in the island; false when the island is off.
    func notifyExternal(title: String, body: String, appName: String?, image: String?, actions: [IslandContent.Action],
                        perform: @escaping (String) -> Void) -> Bool {
        let store = AppStore.shared
        guard store.settings.islandEnabled ?? true, IslandController.shared.isShowing else { return false }
        let key = "system-\(UUID().uuidString)"
        var content = IslandContent(icon: "app.badge.fill", title: title,
                                    subtitle: [appName, body.isEmpty ? nil : body].compactMap { $0 }.joined(separator: " — "),
                                    actions: [.init(id: "open", title: "Open", icon: "arrow.up.forward.app")] + actions)
        content.image = image
        content.level = .attention
        content.status = .information
        noticeOpeners[key] = perform
        let old = activities.filter { $0.appID == Self.noticesID && questions[$0.key] == nil }.dropFirst(5)
        for notice in old { end(appID: Self.noticesID, key: notice.key) }
        update(appID: Self.noticesID, key: key, content: content)
        return true
    }

    /// Questions waiting in the island for the user's answer (see `ask`), by notice key.
    private var questions: [String: CheckedContinuation<String?, Never>] = [:]

    /// Asks in the island and waits until the user picks an action: its id, "dismiss" for the close button, or nil
    /// when the island is off (the caller then asks with a macOS alert). It peeks open and stays on the Waiting page.
    func ask(title: String, body: String, icon: String, appID: UUID?, actions: [IslandContent.Action]) async -> String? {
        let store = AppStore.shared
        guard store.settings.islandEnabled ?? true, IslandController.shared.isShowing else { return nil }
        let key = "question-\(UUID().uuidString)"
        var content = IslandContent(icon: icon, title: title, subtitle: body, actions: Array(actions.prefix(3)))
        content.level = .attention
        content.status = .warning
        // A question must be read whole: it opens the island and stays until answered.
        content.alarm = true
        return await withCheckedContinuation { continuation in
            questions[key] = continuation
            update(appID: Self.noticesID, key: key, content: content)
        }
    }

    private func answer(_ key: String, with id: String?) -> Bool {
        guard let continuation = questions.removeValue(forKey: key) else { return false }
        end(appID: Self.noticesID, key: key)
        continuation.resume(returning: id)
        return true
    }

    private func openNotice(_ key: String, action: String = "open", store: AppStore) {
        let target = noticeTargets.removeValue(forKey: key)
        end(appID: Self.noticesID, key: key)
        withAnimation(IslandMotion.close) { setOpen(false, store: store) }
        if let perform = noticeOpeners.removeValue(forKey: key) { perform(action); return }
        FloatingPanelController.shared.show(store: store)
        if let target { store.requestedMiniAppID = target }
    }

    /// The pointer rests on the closed island (preview mode): it shows a small preview until a click opens it.
    @Published private(set) var previewing = false

    func setPreviewing(_ value: Bool) {
        guard value != previewing else { return }
        withAnimation(value ? IslandMotion.preview : IslandMotion.close) { previewing = value }
    }

    /// A media file carried towards the notch, or one just parked from it (`IslandHelipad.swift`).
    @Published var helipad: IslandHelipad?

    /// Each side of a system change in the notch row: its symbol and name left of the camera, its bar or value right.
    var hudEar: CGFloat {
        guard let hud else { return IslandGeometry.earWidth }
        let pad = IslandGeometry.earPadding, gap = IslandGeometry.notchGap
        let left = pad + 18 + 6 + Self.textWidth(hud.label, .systemFont(ofSize: 12, weight: .semibold)) + gap
        let right = gap + (hud.level != nil ? IslandGeometry.hudBar : Self.textWidth(hud.text, .systemFont(ofSize: 12, weight: .semibold))) + pad
        return ceil(max(left, right, IslandGeometry.earWidth))
    }

    var announcedActivity: Activity? {
        guard let announcing else { return nil }
        return activities.first { $0.id == announcing && isShown($0) }
    }

    private func announce(_ activity: Activity) {
        guard activity.announces else { return }
        let store = AppStore.shared
        let seconds = announceSeconds(in: store)
        let sessionCompletion = activity.waits && activity.content.sessionDestination != nil
        if !sessionCompletion, announcedActivity?.content.sessionDestination != nil { return }
        guard seconds > 0, (!isOpen || sessionCompletion), IslandController.shared.isShowing, !isRevealing else { return }
        // Something waiting stays up a little longer than a process that only started.
        let duration = seconds + (activity.waits ? 2 : 0)
        withAnimation(IslandMotion.open) { announcing = activity.id }
        announceTask?.cancel()
        announceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            withAnimation(IslandMotion.close) { self.announcing = nil }
        }
    }

    /// The island opened, or the pointer came: the announcement gives way.
    func stopAnnouncing() {
        guard announcing != nil else { return }
        announceTask?.cancel()
        announcing = nil
    }

    // MARK: Flights

    /// `orc.island.fly`: while part of an app's page flies into the notch, the app's updates wait here, so its status
    /// appears exactly as the flight lands (see `IslandFlight`).
    private var flightHolds: [UUID: UUID] = [:]
    private var heldUpdates: [UUID: [(key: String, content: IslandContent)]] = [:]
    private var heldEnds: [UUID: [String?]] = [:]

    /// Holds the app's updates until `releaseFlight`, or two seconds at most. Returns the hold's token.
    @discardableResult
    func holdForFlight(_ appID: UUID, landing: (key: String, content: IslandContent)? = nil) -> UUID {
        let token = UUID()
        // A second flight before the first landed keeps what the first one holds.
        if flightHolds[appID] == nil { heldUpdates[appID] = []; heldEnds[appID] = [] }
        flightHolds[appID] = token
        if let landing { heldUpdates[appID, default: []].append(landing) }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            self?.releaseFlight(appID, token: token)
        }
        return token
    }

    /// Applies what the app sent during the flight. A later hold of the same app is left alone.
    @discardableResult
    func releaseFlight(_ appID: UUID, token: UUID) -> Bool {
        guard isCurrentFlight(appID, token: token) else { return false }
        flightHolds[appID] = nil
        let ends = heldEnds.removeValue(forKey: appID) ?? []
        let updates = heldUpdates.removeValue(forKey: appID) ?? []
        for key in ends { end(appID: appID, key: key) }
        for (key, content) in updates { update(appID: appID, key: key, content: content) }
        // Repeated activities deserve the same arrival banner as new ones.
        if let last = updates.last, mayAnnounce(appID, in: AppStore.shared),
           let shown = activities.first(where: { $0.appID == appID && $0.key == last.key }), isShown(shown), !shown.content.alarm {
            announce(shown)
        }
        return true
    }

    func isCurrentFlight(_ appID: UUID, token: UUID) -> Bool { flightHolds[appID] == token }

    /// Wait briefly for the status when the caller didn't attach it to the flight.
    func waitForHeldUpdate(_ appID: UUID, token: UUID, timeout: TimeInterval) async {
        let until = ContinuousClock.now + .seconds(timeout)
        while heldUpdates[appID]?.isEmpty ?? true, isCurrentFlight(appID, token: token), ContinuousClock.now < until {
            do { try await Task.sleep(for: .milliseconds(15)) } catch { return }
        }
    }

    /// Where the island will be, and its bottom corner radius, once the held status of the app is applied: the
    /// announcement of a process that starts, the closed island with the new status, or the island as it is.
    struct FlightLanding {
        var rect: NSRect
        var radius: CGFloat
        /// The status the card turns into on the way; nil when the island stays as it is.
        var activity: Activity?
        var banner = false
    }

    func flightLanding(for appID: UUID, in store: AppStore) -> FlightLanding {
        let current = phase(in: store)
        let dockingSize = CGSize(width: min(92, geometry.notch.width), height: 20)
        let dockingRect = geometry.screenRect(for: dockingSize).offsetBy(dx: 0, dy: -(geometry.notch.height - dockingSize.height) / 2)
        let now = FlightLanding(rect: dockingRect, radius: 10)
        guard current == .idle || current == .compact || current == .banner,
              let held = heldUpdates[appID]?.last else { return now }
        let activity = Activity(appID: appID, key: held.key, content: held.content, updatedAt: Date())
        // A flight always lands as the announcement (see `releaseFlight`), whether the process starts or only changes.
        if isShown(activity), !activity.content.alarm, mayAnnounce(appID, in: store), announceSeconds(in: store) > 0, !isRevealing {
            return FlightLanding(rect: geometry.screenRect(for: bannerSize), radius: Self.radius(for: .banner), activity: activity, banner: true)
        }
        // The closed island shows it when nothing else holds it, or it already did.
        let holder = compactActivity
        guard current != .banner, !activity.content.alarm, isShown(activity),
              holder == nil || holder?.appID == appID else { return now }
        let ears = Self.ears(for: held.content)
        let size = CGSize(width: geometry.notch.width + ears.left + ears.right, height: geometry.notch.height)
        return FlightLanding(rect: geometry.screenRect(for: size).offsetBy(dx: (ears.right - ears.left) / 2, dy: 0),
                             radius: Self.radius(for: .compact), activity: activity)
    }

    /// The island's bottom corner radius in each phase (`IslandView` draws with it).
    static func radius(for phase: Phase) -> CGFloat {
        switch phase {
        case .open: 24
        case .helipad: 22
        case .banner: 20
        case .preview: 15
        case .idle: 12
        case .compact, .hud: 10
        }
    }

    var bannerSize: CGSize {
        CGSize(width: max(IslandGeometry.bannerWidth, geometry.notch.width + IslandGeometry.earWidth * 2),
               height: geometry.notch.height + IslandGeometry.bannerHeight)
    }

    func resize(_ app: MiniAppDefinition, height: CGFloat) {
        pageHeights[app.id] = min(max(height.rounded(), 60), IslandGeometry.maxPageHeight)
    }

    /// Drops activities of apps that were deleted or no longer declare the island.
    func prune(in store: AppStore) {
        // Outside sources (`IslandIngress`) are not apps; their processes stay.
        let ids = Set(islandApps(in: store).map(\.id)).union(IslandIngress.shared.sourceIDs).union([Self.noticesID])
        if activities.contains(where: { !ids.contains($0.appID) }) { activities.removeAll { !ids.contains($0.appID) } }
        if let id = selectedAppID, !ids.contains(id) { selectedAppID = nil }
    }

    /// `key` names which of the app's activities the button was on; the page gets it as `activity`.
    func sendAction(_ action: IslandContent.Action, to appID: UUID, key: String = "main", store: AppStore) {
        if action.id == "open-agent-session",
           let activity = activities.first(where: { $0.appID == appID && $0.key == key }),
           let destination = activity.content.sessionDestination {
            openAgentSession(destination, store: store)
            // Gone to the session: its finished or waiting notice has done its job.
            if activity.waits || activity.content.level == .history { end(appID: appID, key: key, announceStop: false) }
            return
        }
        if action.id == "open-browser-activity",
           let url = activities.first(where: { $0.appID == appID && $0.key == key })?.content.browserURL {
            IslandController.shared.close(store: store)
            NSWorkspace.shared.open(url)
            return
        }
        focus(appID, explicit: true)
        if appID == Self.noticesID {
            if answer(key, with: action.id) { return }
            openNotice(key, action: action.id, store: store)
            return
        }
        if IslandIngress.shared.handles(appID) {
            IslandIngress.shared.action(action.id, source: appID, key: key)
            return
        }
        let data: [String: Any] = ["zone": SurfaceZone.island.rawValue, "id": action.id, "activity": key]
        guard action.opens else {
            SurfacePages.emit(appID: appID, type: "action", data: data)
            return
        }
        IslandController.shared.close(store: store)
        openApp(appID, store: store)
        // The tab is in front by now, so the page can move focus to the item the action is about.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            SurfacePages.emit(appID: appID, type: "action", data: data)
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
        if helipad?.isShown == true { return .helipad }
        if isOpen { return .open }
        if hud != nil { return .hud }
        if announcedActivity != nil { return .banner }
        if previewing, compactActivity != nil { return .preview }
        return compactActivity == nil ? .idle : .compact
    }

    func activeMiniApps(in store: AppStore) -> [MiniAppDefinition] {
        var seen = Set<UUID>()
        return live.compactMap { activity in
            guard activity.content.level != .ambient, seen.insert(activity.appID).inserted else { return nil }
            guard let app = store.miniApp(with: activity.appID), app.runtimeID != "token-usage" else { return nil }
            return app
        }
    }

    var hasRunningAgentSessions: Bool { sessionActivities.contains { $0.content.level == .live } }

    func hasActiveAppsStrip(in store: AppStore) -> Bool {
        hasRunningAgentSessions || !activeMiniApps(in: store).isEmpty
    }

    func overviewBodyHeight(in store: AppStore) -> CGFloat {
        IslandGeometry.overviewHeight(rowContents(overviewActivities))
            + (hasActiveAppsStrip(in: store) ? IslandGeometry.activeAppsStripHeight : 0)
    }

    func bodyHeight(for page: Page, in store: AppStore) -> CGFloat {
        switch page {
        case .overview: return overviewBodyHeight(in: store)
        case .launcher: return IslandGeometry.launcherHeight(launcherApps(in: store).count + 1)
        case .sessions:
            return max(88, IslandGeometry.overviewHeight(rowContents(sessionActivities)))
                + (tokenUsageApp(in: store) == nil ? 0 : IslandGeometry.agentTabsHeight)
        case .app(let id): return bodyHeight(for: store.allMiniApps.first { $0.id == id })
        }
    }

    func webPageHeight(for appID: UUID) -> CGFloat {
        let tabsHeight = isTokenUsagePage(.app(appID), in: .shared) ? IslandGeometry.agentTabsHeight : 0
        return min(geometry.availablePageHeight - IslandGeometry.webPageVerticalInset * 2 - tabsHeight,
                   pageHeights[appID] ?? IslandGeometry.defaultPageHeight)
    }

    func bodyHeight(for app: MiniAppDefinition?) -> CGFloat {
        guard let app else { return 0 }
        if app.runtimeID == CoreMiniApps.mediaID { return IslandGeometry.mediaShelfHeight }
        if app.runtimeWebManifest?.entry(for: .island) != nil {
            let tabsHeight = app.runtimeID == "token-usage" ? IslandGeometry.agentTabsHeight : 0
            return webPageHeight(for: app.id) + IslandGeometry.webPageVerticalInset * 2 + tabsHeight
        }
        let content = activity(for: app.id)?.content
        if content?.style == .media { return IslandGeometry.mediaCardHeight - (content?.progress == nil ? 26 : 0) }
        return 64 + (content?.progress != nil ? 12 : 0) + (content?.actions.isEmpty == false ? 36 : 0)
    }

    func openMode(in store: AppStore) -> IslandOpenMode {
        IslandOpenMode(rawValue: store.settings.islandOpenMode ?? "") ?? .preview
    }

    func titleMode(in store: AppStore) -> IslandTitleMode {
        IslandTitleMode(rawValue: store.settings.islandTitleMode ?? "") ?? .short
    }

    static func textWidth(_ text: String, _ font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    // MARK: Closed island

    /// The width of an activity's mark beside the camera: its cover, else its icon.
    static func glyphWidth(_ content: IslandContent) -> CGFloat {
        content.image != nil ? IslandGeometry.compactArtwork : 15
    }

    /// The width of an activity's value: the equalizer for media, else the ring and the text (live time or `trailing`).
    static func valueWidth(_ content: IslandContent, at now: Date = Date()) -> CGFloat {
        if content.style == .media { return IslandGeometry.equalizerWidth }
        let text = content.trailingText(at: now).map { textWidth($0, .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)) } ?? 0
        let ring: CGFloat = content.progress != nil ? 14 : 0
        return text + ring + (text > 0 && ring > 0 ? 5 : 0)
    }

    /// Each ear sized to what it holds, so the closed island is only as wide as its content and the two sides may differ:
    /// the activity's mark left of the camera, its value right of it.
    func compactEars(in store: AppStore) -> (left: CGFloat, right: CGFloat) {
        guard let content = compactActivity?.content else { return (IslandGeometry.earWidth, IslandGeometry.earWidth) }
        return Self.ears(for: content)
    }

    static func ears(for content: IslandContent) -> (left: CGFloat, right: CGFloat) {
        let pad = IslandGeometry.earPadding, gap = IslandGeometry.notchGap
        let left = pad + Self.glyphWidth(content) + gap
        let right = gap + Self.valueWidth(content) + pad
        return (max(IslandGeometry.earWidth, ceil(left)), max(IslandGeometry.earWidth, ceil(right)))
    }

    /// Each ear of the preview: the closed island's wider ear, a little wider, so the island grows mostly downwards.
    func previewEar(in store: AppStore) -> CGFloat {
        let ears = compactEars(in: store)
        return max(ears.left, ears.right) + IslandGeometry.previewGrow
    }

    /// How far the island's centre sits right of the notch's centre: the closed island's ears may differ in width.
    func centerShift(in store: AppStore) -> CGFloat {
        guard phase(in: store) == .compact else { return 0 }
        let ears = compactEars(in: store)
        return (ears.right - ears.left) / 2
    }

    func showsIdleHandle(in store: AppStore) -> Bool {
        !geometry.hasNotch && !isRevealing && !islandApps(in: store).isEmpty
    }

    /// The island on screen, for the pointer.
    func islandRect(in store: AppStore) -> NSRect {
        geometry.screenRect(for: size(in: store)).offsetBy(dx: centerShift(in: store), dy: 0)
    }

    func size(in store: AppStore) -> CGSize {
        let notch = geometry.notch
        switch phase(in: store) {
        case .idle: return showsIdleHandle(in: store) ? IslandGeometry.idleHandle : notch
        case .compact:
            let ears = compactEars(in: store)
            return CGSize(width: notch.width + ears.left + ears.right, height: notch.height)
        case .hud:
            return CGSize(width: notch.width + hudEar * 2, height: notch.height)
        case .preview:
            let ear = previewEar(in: store)
            return CGSize(width: notch.width + ear * 2, height: notch.height + IslandGeometry.previewLine)
        case .banner:
            return bannerSize
        case .helipad:
            return helipadSize
        case .open:
            let requestedHeight = showingSettings ? IslandGeometry.settingsHeight :  bodyHeight(for: displayedPage(in: store), in: store)
            let bannerHeight = openSessionBanner == nil ? 0 : IslandGeometry.bannerHeight
            let height = min(geometry.availablePageHeight, requestedHeight + bannerHeight)
            return CGSize(width: geometry.expandedWidth, height: notch.height + height)
        }
    }

    /// Horizontal back returns to open activity without entering the launcher.
    func horizontalBackPage(in store: AppStore) -> Page? {
        switch displayedPage(in: store) {
        case .app: return appBackPage == .launcher ? .overview : appBackPage
        case .sessions: return .overview
        case .overview, .launcher: return nil
        }
    }

    func select(_ appID: UUID, store: AppStore) { select(.app(appID), store: store) }

    private(set) var appBackPage: Page = .overview

    /// Change routes once and deliver lifecycle events to the old and new web pages.
    func select(_ page: Page, store: AppStore) {
        if let id = page.appID, !islandApps(in: store).contains(where: { $0.id == id }) { return }
        let current = displayedPage(in: store)
        guard current != page else { return }
        if let id = current.appID { SurfacePages.emit(appID: id, type: "close", data: ["zone": SurfaceZone.island.rawValue]) }
        if page.appID != nil, current.appID == nil { appBackPage = current }
        route = page
        if isOpen { IslandMotion.tap() }
        if let id = page.appID {
            selectedAppID = id
            SurfacePages.emit(appID: id, type: "open", data: ["zone": SurfaceZone.island.rawValue])
        }
    }

    func openAgentSession(_ destination: AgentSessionDestination, store: AppStore) {
        stopAnnouncing()
        IslandController.shared.close(store: store)
        destination.open()
    }

    var openSessionBanner: Activity? {
        guard isOpen, !showingSettings, let announcedActivity,
              announcedActivity.content.sessionDestination != nil else { return nil }
        return announcedActivity
    }

    var isRevealing: Bool { revealUntil.map { $0 > Date() } ?? false }

    /// The menu bar strip the island hides right now: the notch on a notched screen, plus the ears while they show.
    func coveredStrip(in store: AppStore) -> (notch: NSRect?, ears: NSRect?) {
        let notch = geometry.hasNotch ? geometry.screenRect(for: geometry.notch) : nil
        guard IslandController.shared.isShowing, !isRevealing, phase(in: store) != .idle else { return (notch, nil) }
        let rect = islandRect(in: store)
        return (notch, NSRect(x: rect.minX, y: geometry.screenFrame.maxY - geometry.notch.height, width: rect.width, height: geometry.notch.height))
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
        if value { stopAnnouncing() }
        pinned = value
        if value { setOpen(true, store: store) } else { IslandController.shared.closeIfOutside(store: store) }
    }

    func unpinAndClose(store: AppStore) {
        pinned = false
        setOpen(false, store: store)
    }

    /// Clicking a live activity opens its controls when the mini-app has a notch page or native card.
    func openFromActivity(_ activity: Activity?, store: AppStore) {
        guard !isOpen else { return }
        // The island opens where it was left (see `setOpen`); only a first open jumps straight to the app's controls.
        if let activity, !activity.waits, lastPage == nil, waiting.isEmpty,
           islandApps(in: store).contains(where: { $0.id == activity.appID }) {
            if Self.isRunningTimer(activity.content) { preferredTimerID = activity.id }
            setOpen(true, store: store, at: .app(activity.appID))
        } else {
            setOpen(true, store: store, at: activity?.waits == true ? .overview : nil)
        }
    }

    func setOpen(_ open: Bool, store: AppStore, at page: Page? = nil) {
        guard open != isOpen else { return }
        // A normal reopen returns to the selected timer while it still runs.
        if open {
            guard !isRevealing else { return }
            let timerPage = preferredTimer.flatMap { timer in
                islandApps(in: store).contains(where: { $0.id == timer.appID }) ? Page.app(timer.appID) : nil
            }
            // Back to the page the island was left on; a waiting notice or question takes it to the overview instead.
            route = page ?? (waiting.isEmpty ? lastPage : .overview) ?? timerPage ?? .overview
            appBackPage = .overview
        }
        isOpen = open
        if open {
            IslandMotion.tap()
            stopAnnouncing()
            hudTask?.cancel()
            hud = nil
        } else {
            showingSettings = false
            expandedID = nil
        }
        previewing = false
        // The process last opened in the island takes the closed island on leaving.
        if !open, case .app(let id) = displayedPage(in: store) { focus(id, explicit: true) }
        if let id = displayedPage(in: store).appID {
            // The app seen last stays in the closed island (see `compactActivity`) and opens first next time.
            if !open { selectedAppID = id }
            SurfacePages.emit(appID: id, type: open ? "open" : "close", data: ["zone": SurfaceZone.island.rawValue])
        }
        if !open {
            lastPage = displayedPage(in: store)
            route = .overview
        }
    }

    /// The page the island was closed on.
    private var lastPage: Page?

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
    var dropService: IslandService?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func dropOperation(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let window, let service = dropService, !IslandController.shared.isDraggingFromShelf,
              service.acceptsLibraryDrop(at: window.convertPoint(toScreen: sender.draggingLocation)),
              !IslandDropPasteboard.items(from: sender.draggingPasteboard).isEmpty else { return [] }
        if sender.draggingSourceOperationMask.contains(.copy) { return .copy }
        if sender.draggingSourceOperationMask.contains(.link) { return .link }
        return []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dropOperation(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dropOperation(sender) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { !dropOperation(sender).isEmpty }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard !dropOperation(sender).isEmpty else { return false }
        let items = IslandDropPasteboard.items(from: sender.draggingPasteboard, includeBytes: true)
        guard !items.isEmpty else { return false }
        dropService?.park(items)
        return true
    }
}

@MainActor
final class IslandController {
    static let shared = IslandController()

    private let alarmCue = IslandAlarmCue()

    func playWaveChime() { alarmCue.playChime() }

    private var panel: IslandPanel?

    /// Something opened the island by itself (an alarm): its buttons take clicks before the pointer arrives.
    func acceptPointer() { panel?.ignoresMouseEvents = false }
    /// The island is on screen (it may still be only the notch).
    var isShowing: Bool { panel != nil }
    var panelWindow: NSWindow? { panel }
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
        storeObserver = store.$settings.combineLatest(store.$runtimeWebApps, RivalNotchApps.shared.$running)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.sync(store: store) } }
    }

    /// Shows or hides the island to match the setting. Safe to call again whenever settings or apps change.
    func sync(store: AppStore) {
        service.prune(in: store)
        // Off in Settings, or giving way to another notch app that runs (NotchApps): Orc keeps working, only the drawing stops.
        let enabled = (store.settings.islandEnabled ?? true) && !RivalNotchApps.shared.isYielding(in: store)
        if enabled, panel == nil { start(store: store) }
        if !enabled, panel != nil { stop() }
        if enabled, let panel {
            service.refreshGeometry()
            if panel.frame != service.geometry.windowFrame { panel.setFrame(service.geometry.windowFrame, display: true) }
            alarmCue.refresh(service: service)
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
        let hosting = IslandHostingView(rootView: IslandView(store: store, service: service))
        hosting.dropService = service
        hosting.registerForDraggedTypes(IslandDropPasteboard.types)
        panel.contentView = hosting
        panel.orderFrontRegardless()
        self.panel = panel
        alarmCue.install(service: service)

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
        // A press starts no drag yet: remember the drag pasteboard, so a drag that begins after it can be told apart.
        // A release ends whatever was carried.
        let press: (NSEvent) -> Void = { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.type == .leftMouseDown { self.dragBaseline = NSPasteboard(name: .drag).changeCount }
                else { self.releaseCarry() }
            }
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp], handler: press) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp], handler: { event in press(event); return event }) {
            monitors.append(local)
        }
        if let swipes = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handleScroll(event, store: store) == true ? nil : event }
        }) {
            monitors.append(swipes)
        }
        if let keyboard = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.keyCode == 53, event.window === self.panel, self.service.isOpen, !self.menuOpen else { return event }
                self.close(store: store)
                return nil
            }
        }) {
            monitors.append(keyboard)
        }
        observers.append(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in MainActor.assumeIsolated {
                guard let self else { return }
                self.alarmCue.refresh(service: self.service)
            } })
        observers.append(Timer.publish(every: 0.75, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in MainActor.assumeIsolated {
                guard let self, self.service.hasLitActivity || self.service.waveArrival != nil
                    || self.service.clipboardArrival != nil else { return }
                self.alarmCue.refresh(service: self.service)
            } })
        var clipboardCount = NSPasteboard.general.changeCount
        observers.append(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    let count = NSPasteboard.general.changeCount
                    guard count != clipboardCount else { return }
                    clipboardCount = count
                    guard let self,
                          let clipboard = self.service.islandApps(in: store).first(where: { $0.runtimeID == "clipboard-history" }),
                          self.service.mayAnnounce(clipboard.id, in: store) else { return }
                    self.service.showClipboardCue()
                }
            })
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
                    self.alarmCue.refresh(service: self.service)
                }
            })
    }

    private func stop() {
        alarmCue.hide()
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        observers = []
        pendingToggle?.cancel()
        pendingToggle = nil
        releaseCarry()
        service.endCarry()
        service.unpinAndClose(store: .shared)
        returnFocus()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    private var swipeTravel: CGFloat = 0
    private var swipeFired = false
    private enum SwipeAxis { case horizontal, navigation, content }
    private var swipeAxis: SwipeAxis?
    private var lastWheelSwitch = Date.distantPast

    /// A swipe in the notch header navigates even when the page below it can scroll.
    private func handleScroll(_ event: NSEvent, store: AppStore) -> Bool {
        guard let panel, event.window === panel, service.isOpen, !service.showingSettings else { return false }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        let fromTop = panel.frame.height - event.locationInWindow.y
        let inHeader = fromTop <= service.geometry.notch.height
        let page = service.displayedPage(in: store)
        let overActiveApps = page == .overview && !inHeader
            && fromTop <= service.geometry.notch.height + IslandGeometry.activeAppsStripHeight
            && service.hasActiveAppsStrip(in: store)
        let horizontalBack = service.horizontalBackPage(in: store)
        guard event.hasPreciseScrollingDeltas else {
            guard let horizontalBack, !overActiveApps, dx > abs(dy),
                  Date().timeIntervalSince(lastWheelSwitch) > 0.35 else { return false }
            lastWheelSwitch = Date()
            withAnimation(IslandMotion.swipe) { service.select(horizontalBack, store: store) }
            return true
        }
        if event.phase == .began || event.phase == .mayBegin {
            swipeTravel = 0
            swipeFired = false
            swipeAxis = nil
        }
        if !event.momentumPhase.isEmpty { return swipeAxis == .horizontal || swipeAxis == .navigation }
        if event.phase == .ended || event.phase == .cancelled { settleDrag() }
        guard event.phase == .began || event.phase == .changed else {
            return swipeAxis == .horizontal || swipeAxis == .navigation
        }
        if swipeAxis == nil, max(abs(dx), abs(dy)) > 2 {
            if abs(dx) > abs(dy) * 1.2 {
                let movesRight = (event.isDirectionInvertedFromDevice ? dx : -dx) > 0
                let overReply = service.expandedID != nil && !inHeader
                swipeAxis = !overActiveApps && !overReply && horizontalBack != nil && movesRight ? .horizontal : .content
            } else {
                let height = page == .launcher ? IslandGeometry.unclampedLauncherHeight(service.launcherApps(in: store).count + 1)
                    : service.bodyHeight(for: page, in: store)
                let webPage = page.appID.flatMap { store.miniApp(with: $0)?.runtimeWebManifest?.entry(for: .island) }
                let fits = height <= service.geometry.availablePageHeight
                // Over the cards the swipe scrolls them (a reply, a long list); it never jumps to the app list.
                // The Library shelf scrolls its thumbnails the same way.
                let overCards = page == .overview || page == .sessions
                    || page.appID.flatMap { store.miniApp(with: $0)?.runtimeID } == CoreMiniApps.mediaID
                let canNavigate = inHeader || (webPage == nil && fits && !overCards)
                swipeAxis = canNavigate ? .navigation : .content
            }
        }
        guard let swipeAxis, swipeAxis != .content else { return false }
        let delta = swipeAxis == .horizontal ? dx : dy
        swipeTravel += event.isDirectionInvertedFromDevice ? delta : -delta
        if !swipeFired, swipeAxis == .horizontal {
            service.dragOffset = max(-48, min(48, swipeTravel * 0.45))
        }
        if !swipeFired, abs(swipeTravel) > 30 {
            swipeFired = true
            settleDrag()
            if swipeAxis == .horizontal {
                if swipeTravel > 0, let horizontalBack {
                    withAnimation(IslandMotion.swipe) { service.select(horizontalBack, store: store) }
                }
            } else {
                withAnimation(IslandMotion.launcherReveal) {
                    service.select(swipeTravel > 0 ? .launcher : .overview, store: store)
                }
            }
        }
        return true
    }

    private func settleDrag() {
        guard service.dragOffset != 0 else { return }
        withAnimation(IslandMotion.swipe) { service.dragOffset = 0 }
    }

    /// The island takes the pointer only over its own shape (or the notch, where hovering opens it).
    /// After the pin comes off: the island closes at once when the pointer is not on it.
    func closeIfOutside(store: AppStore) {
        guard let panel, service.isOpen, !menuOpen, service.expandedID == nil else { return }
        guard !contains(NSEvent.mouseLocation, store: store) else { return }
        withAnimation(IslandMotion.close) { service.setOpen(false, store: store) }
        panel.ignoresMouseEvents = true
        returnFocus()
    }

    func close(store: AppStore) {
        guard let panel, service.isOpen else { return }
        pendingToggle?.cancel()
        pendingToggle = nil
        withAnimation(IslandMotion.close) {
            service.unpinAndClose(store: store)
        }
        panel.ignoresMouseEvents = true
        returnFocus()
    }

    /// Over the island's shape. Once it is open or previewing, a margin around it (more below) still counts, so the
    /// pointer can drift off the edge a little without closing it.
    private func contains(_ point: NSPoint, store: AppStore) -> Bool {
        let rect = service.islandRect(in: store)
        guard service.isOpen || service.previewing else { return rect.insetBy(dx: -4, dy: -4).contains(point) }
        let side = IslandGeometry.keepOpenMargin, below = IslandGeometry.keepOpenMarginBelow
        // The top reaches past the screen's edge: a fast move up stops at the very last row of pixels, which a rect
        // ending exactly at the edge does not contain.
        return NSRect(x: rect.minX - side, y: rect.minY - below, width: rect.width + side * 2, height: rect.height + below + 8).contains(point)
    }

    // MARK: Helipad (a media file carried towards the notch)

    /// The drag pasteboard's count when the button went down; a higher count means a drag began after the press.
    private var dragBaseline = NSPasteboard(name: .drag).changeCount
    /// Nil when no drag was read yet, empty when it carries nothing to park.
    private var carriedItems: [IslandDropItem]?
    private var carryWatch: Task<Void, Never>?
    /// The island's own shelf is dragging a file out: it must not land back on the pad.
    var isDraggingFromShelf = false

    /// Called on every pointer move. True while a pad is out: the rest of the hover logic stays quiet meanwhile.
    private func trackCarry(at point: NSPoint) -> Bool {
        guard let panel else { return false }
        if case .some(let stage) = service.helipad?.stage, stage != .approaching {
            // Landing or showing the result: keep the pointer over the pad.
            panel.ignoresMouseEvents = !service.fullPadRect.contains(point)
            return true
        }
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            let awaitingDrop = service.helipad?.armed == true
            releaseCarry()
            return awaitingDrop
        }
        let board = NSPasteboard(name: .drag)
        if board.changeCount != dragBaseline {
            dragBaseline = board.changeCount
            carriedItems = isDraggingFromShelf ? [] : IslandDropPasteboard.items(from: board)
        }
        guard let items = carriedItems, !items.isEmpty, !service.isRevealing else { return false }
        watchCarry()
        service.carry(items, to: point)
        guard service.helipad?.isShown == true else { return false }
        pendingToggle?.cancel()
        pendingToggle = nil
        // The panel takes the pointer only over the pad, so a drop elsewhere still reaches the app below.
        panel.ignoresMouseEvents = !service.acceptsLibraryDrop(at: point)
        return true
    }

    /// Some drags end without a release reaching the monitor (a drop that the source app swallows): check the button.
    private func watchCarry() {
        guard carryWatch == nil else { return }
        carryWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self else { return }
                if NSEvent.pressedMouseButtons & 1 == 0 {
                    self.releaseCarry()
                    return
                }
            }
        }
    }

    private func releaseCarry() {
        carryWatch?.cancel()
        carryWatch = nil
        carriedItems = nil
        dragBaseline = NSPasteboard(name: .drag).changeCount
        // A drop on the pad moves it on to landing; anything else folds the pad away. The release can reach the monitor
        // before the drop reaches the pad, so an armed pad waits a moment for it instead of folding and coming back.
        guard let helipad = service.helipad, helipad.stage == .approaching else { return }
        let wait: UInt64 = helipad.armed ? 400_000_000 : 0
        Task { [weak self] in
            if wait > 0 { try? await Task.sleep(nanoseconds: wait) }
            guard let self, self.carriedItems == nil, self.service.helipad?.stage == .approaching else { return }
            self.service.endCarry()
            if let panel = self.panel {
                panel.ignoresMouseEvents = !self.service.islandRect(in: .shared).contains(NSEvent.mouseLocation)
            }
        }
    }

    private func pointerMoved(store: AppStore) {
        guard let panel else { return }
        let point = NSEvent.mouseLocation
        if trackCarry(at: point) { return }
        let inside = contains(point, store: store)
        let hasContent = (service.geometry.hasNotch || service.showsIdleHandle(in: store)
            || service.compactActivity != nil || service.announcedActivity != nil || service.isOpen) && !service.isRevealing
        let hitArea = service.islandRect(in: store).insetBy(dx: -2, dy: -2)
        panel.ignoresMouseEvents = !(hitArea.contains(point) && hasContent)
        // Preview mode: resting on the closed island shows the preview; leaving the island ends it.
        if service.openMode(in: store) == .preview, !service.isOpen {
            // The preview goes the moment the pointer leaves; only the full island waits a moment (Closes).
            service.setPreviewing(inside && hasContent)
        }

        // Hovering, hover effects and the pointer only work in the key window, so the open island takes key status (the
        // app in front stays in front). Moving away gives the keyboard back.
        if hitArea.contains(point) && hasContent && service.isOpen { takeFocus() }
        if inside && hasContent && !service.isOpen {
            // Click mode opens from the island's own tap; hover modes wait the mode's delay.
            if let delay = service.openMode(in: store).delay(pause: store.settings.islandOpenDelay) { schedule(open: true, after: delay, store: store) }
        } else if !inside && service.isOpen && !menuOpen && (service.pinned || service.openMode(in: store) == .click) {
            // Click mode: opened by a click, so it stays until a click outside (see `outsideClick`); the keyboard goes back.
            pendingToggle?.cancel()
            pendingToggle = nil
            returnFocus()
        } else if !inside && service.isOpen && !menuOpen {
            // Closes a moment after the pointer leaves (unless it comes back), except while the covered-items menu is
            // open below it.
            schedule(open: false, after: IslandService.closeDelay(in: store), store: store)
        } else {
            pendingToggle?.cancel()
            pendingToggle = nil
        }
    }

    /// Click mode: a click anywhere outside the open island closes it.
    /// A click anywhere outside the open island closes it at once, in every mode (not the keep-open margin: that is
    /// only for a drifting pointer). The pin keeps it open.
    private func outsideClick(store: AppStore) {
        guard let panel, service.isOpen, !menuOpen, !service.pinned else { return }
        guard !service.islandRect(in: store).insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) else { return }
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
            guard self.contains(NSEvent.mouseLocation, store: store) == open else { return }
            withAnimation(IslandMotion.toggle(open)) { self.service.setOpen(open, store: store) }
            self.panel?.ignoresMouseEvents = !open
            if open { self.takeFocus() } else { self.returnFocus() }
        }
    }
}

/// What opens the island's full view. Leaving the island always closes it at once.
enum IslandOpenMode: String, CaseIterable, Identifiable {
    /// Hovering shows a small preview of what the closed island holds; a click opens it fully.
    case preview, hover, delayed, click

    var id: String { rawValue }

    var title: String {
        switch self {
        case .preview: "Preview, click"
        case .hover: "Hover"
        case .delayed: "Hover, after a pause"
        case .click: "Click"
        }
    }

    var help: String {
        switch self {
        case .preview: "Hovering shows a small preview with its controls; a click opens the island fully"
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
        case .click, .preview: nil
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
