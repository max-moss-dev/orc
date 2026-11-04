import AppKit
import ApplicationServices
import ScreenCaptureKit

/// A menu bar item of another app that the user cannot see: macOS hid it behind the notch (no room left), or the
/// island's ears cover it. Orc's own menu bar menu lists these so they can still be opened.
struct CoveredMenuBarItem: Identifiable, Equatable {
    enum Cover: Equatable { case notch, island }

    let windowID: CGWindowID
    /// Global Quartz coordinates (top-left origin), as the window server reports them.
    let bounds: CGRect
    let cover: Cover
    var name: String
    /// The app that owns the item, when known. Since macOS 26 every item's window belongs to Control Center, so this
    /// comes from the window name or from Accessibility, not from the window owner.
    var appPID: pid_t?
    /// What the item looks like in the menu bar; needs Screen Recording access.
    var image: NSImage?
    var id: CGWindowID { windowID }

    /// The owning app's icon at menu size.
    var appIcon: NSImage? {
        guard let appPID, let image = NSRunningApplication(processIdentifier: appPID)?.icon?.copy() as? NSImage else { return nil }
        image.size = NSSize(width: 16, height: 16)
        return image
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.windowID == rhs.windowID && lhs.bounds == rhs.bounds && lhs.cover == rhs.cover && lhs.name == rhs.name
            && lhs.appPID == rhs.appPID && (lhs.image == nil) == (rhs.image == nil)
    }
}

@MainActor
enum CoveredMenuBarItems {
    /// Status item windows of other apps that are hidden: off screen (macOS hides items that do not fit beside the
    /// notch), under the notch, or under the island's ears. Rects are Cocoa screen coordinates (bottom-left origin).
    static func hidden(notch: NSRect?, ears: NSRect?) -> [CoveredMenuBarItem] {
        guard let primary = NSScreen.screens.first?.frame else { return [] }
        // Quartz puts the origin at the top left of the primary screen.
        func quartz(_ rect: NSRect) -> CGRect { CGRect(x: rect.minX, y: primary.maxY - rect.maxY, width: rect.width, height: rect.height) }
        let notchRect = notch.map(quartz)
        let earsRect = ears.map(quartz)
        let own = ProcessInfo.processInfo.processIdentifier
        let windows = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let apps = NSWorkspace.shared.runningApplications
        let found = windows.compactMap { info -> (CGWindowID, CGRect, CoveredMenuBarItem.Cover, String?)? in
            guard info[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.statusWindow)),
                  info[kCGWindowOwnerPID as String] as? pid_t != own,
                  let number = info[kCGWindowNumber as String] as? Int,
                  let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo),
                  bounds.width > 4, bounds.width < 400, bounds.height > 10 else { return nil }
            let onScreen = info[kCGWindowIsOnscreen as String] as? Bool ?? false
            let cover: CoveredMenuBarItem.Cover
            if !onScreen || notchRect?.intersects(bounds) == true { cover = .notch }
            else if earsRect?.intersects(bounds) == true { cover = .island }
            else { return nil }
            return (CGWindowID(number), bounds, cover, info[kCGWindowName as String] as? String)
        }
        var unnamed = 0
        return found.sorted { $0.1.minX < $1.1.minX }.map { id, bounds, cover, windowName in
            var item = describe(windowName: windowName, apps: apps, windowID: id, bounds: bounds, cover: cover)
            if item.name.isEmpty { unnamed += 1; item.name = "Menu bar item \(unnamed)" }
            return item
        }
    }

    /// A name from the window title, which macOS gives only with Screen Recording access: an app's bundle id
    /// ("info.eurocomp.TimingHelper.mainStatusItem"), a system extra ("com.apple.menuextra.vpn", "Battery"), or "Item-0".
    private static func describe(windowName: String?, apps: [NSRunningApplication], windowID: CGWindowID,
                                 bounds: CGRect, cover: CoveredMenuBarItem.Cover) -> CoveredMenuBarItem {
        var item = CoveredMenuBarItem(windowID: windowID, bounds: bounds, cover: cover, name: "")
        guard let title = windowName, !title.isEmpty, !title.hasPrefix("Item-"), UUID(uuidString: title) == nil else { return item }
        if let app = apps.first(where: { app in app.bundleIdentifier.map { title == $0 || title.hasPrefix($0 + ".") } ?? false }) {
            item.name = app.localizedName ?? title
            item.appPID = app.processIdentifier
        } else if title.hasPrefix("com.apple.menuextra.") {
            item.name = String(title.dropFirst("com.apple.menuextra.".count)).capitalized
        } else {
            item.name = title
        }
        return item
    }

    /// With Accessibility access: finds the app behind each item by the position of its menu extra, for the real name,
    /// icon and a click. Runs off the main thread, because asking every app can take a moment.
    static func identify(_ items: [CoveredMenuBarItem]) async -> [CoveredMenuBarItem] {
        guard AXIsProcessTrusted(), !items.isEmpty else { return items }
        let candidates = NSWorkspace.shared.runningApplications
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            .map { ($0.processIdentifier, $0.localizedName ?? "App") }
        return await Task.detached(priority: .userInitiated) {
            var found = items
            for (pid, name) in candidates {
                for (_, frame) in extras(of: pid) {
                    guard let index = found.firstIndex(where: { abs($0.bounds.minX - frame.minX) < 4 }) else { continue }
                    // System extras all belong to one process; keep their own window names ("WiFi", "Battery").
                    if found[index].appPID == nil || found[index].name.hasPrefix("Menu bar item") { found[index].name = name }
                    found[index].appPID = pid
                }
            }
            return found
        }.value
    }

    /// Pictures of the items as they look in the menu bar, keyed by window. Empty without Screen Recording access.
    static func capture(_ items: [CoveredMenuBarItem]) async -> [CGWindowID: NSImage] {
        guard #available(macOS 14.0, *), CGPreflightScreenCaptureAccess(), !items.isEmpty,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) else { return [:] }
        let wanted = Set(items.map(\.windowID))
        var images: [CGWindowID: NSImage] = [:]
        for window in content.windows where wanted.contains(window.windowID) {
            let config = SCStreamConfiguration()
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            config.width = Int(window.frame.width * scale)
            config.height = Int(window.frame.height * scale)
            config.showsCursor = false
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window),
                                                                          configuration: config),
                  !isBlank(image) else { continue }
            let picture = NSImage(cgImage: image, size: window.frame.size)
            // Menu rows are about 18 pt tall; keep the item's shape.
            let height: CGFloat = 18
            picture.size = NSSize(width: window.frame.width * height / max(window.frame.height, 1), height: height)
            images[window.windowID] = picture
        }
        return images
    }

    /// A window macOS keeps off screen captures as fully transparent.
    private static func isBlank(_ image: CGImage) -> Bool {
        guard let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return true }
        let length = CFDataGetLength(data)
        let alpha = image.alphaInfo
        guard alpha != .none, alpha != .noneSkipLast, alpha != .noneSkipFirst else { return false }
        let offset = (alpha == .premultipliedFirst || alpha == .first) ? 0 : 3
        var index = offset
        while index < length {
            if bytes[index] > 8 { return false }
            index += 4 * 7
        }
        return true
    }

    /// Clicks the item through Accessibility. False when Orc is not trusted or the item's app is unknown.
    static func press(_ item: CoveredMenuBarItem) -> Bool {
        guard AXIsProcessTrusted(), let pid = item.appPID else { return false }
        guard let extra = extras(of: pid).first(where: { abs($0.1.minX - item.bounds.minX) < 4 })?.0 else { return false }
        return AXUIElementPerformAction(extra, kAXPressAction as CFString) == .success
    }

    /// The app's menu bar extras and their frames.
    private nonisolated static func extras(of pid: pid_t) -> [(AXUIElement, CGRect)] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var barValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &barValue) == .success,
              let barValue, CFGetTypeID(barValue) == AXUIElementGetTypeID() else { return [] }
        var childrenValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(barValue as! AXUIElement, kAXChildrenAttribute as CFString, &childrenValue) == .success,
              let children = childrenValue as? [AXUIElement] else { return [] }
        return children.compactMap { child in
            var positionValue: CFTypeRef?
            var point = CGPoint.zero
            guard AXUIElementCopyAttributeValue(child, kAXPositionAttribute as CFString, &positionValue) == .success,
                  let positionValue, CFGetTypeID(positionValue) == AXValueGetTypeID(),
                  AXValueGetValue(positionValue as! AXValue, .cgPoint, &point) else { return nil }
            var sizeValue: CFTypeRef?
            var size = CGSize.zero
            if AXUIElementCopyAttributeValue(child, kAXSizeAttribute as CFString, &sizeValue) == .success,
               let sizeValue, CFGetTypeID(sizeValue) == AXValueGetTypeID() {
                AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
            }
            return (child, CGRect(origin: point, size: size))
        }
    }
}

/// Keeps the list of hidden menu bar items, with names and pictures, for Orc's menu bar menu.
@MainActor
final class MenuBarOverflow: ObservableObject {
    static let shared = MenuBarOverflow()

    @Published private(set) var items: [CoveredMenuBarItem] = []
    @Published private(set) var canClick = AXIsProcessTrusted()
    @Published private(set) var canShowIcons = CGPreflightScreenCaptureAccess()
    private var images: [CGWindowID: (width: CGFloat, image: NSImage)] = [:]
    private var timer: Timer?
    private var refreshing = false
    /// What the last name and picture lookup covered; asking every app again is skipped while nothing changed.
    private var lastLookup: [String] = []

    private init() {}

    func start() {
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in Task { @MainActor in MenuBarOverflow.shared.refresh() } }
    }

    func refresh() {
        guard !refreshing else { return }
        canClick = AXIsProcessTrusted()
        canShowIcons = CGPreflightScreenCaptureAccess()
        let strip = IslandService.shared.coveredStrip(in: .shared)
        var found = CoveredMenuBarItems.hidden(notch: strip.notch, ears: strip.ears)
        for index in found.indices { found[index].image = cachedImage(for: found[index]) }
        if found.map(\.windowID) != items.map(\.windowID) || found.map(\.cover) != items.map(\.cover) {
            // Keep names already found for the same windows until the next lookup lands.
            for index in found.indices {
                if let old = items.first(where: { $0.windowID == found[index].windowID }), found[index].appPID == nil {
                    found[index].name = old.name
                    found[index].appPID = old.appPID
                }
            }
            items = found
        }
        let key = found.map { "\($0.windowID):\(Int($0.bounds.minX)):\(Int($0.bounds.width))" } + ["\(canClick)", "\(canShowIcons)"]
        guard key != lastLookup else { return }
        lastLookup = key
        let snapshot = found
        refreshing = true
        Task { @MainActor in
            defer { refreshing = false }
            var named = await CoveredMenuBarItems.identify(snapshot)
            let missing = named.filter { cachedImage(for: $0) == nil }
            for (id, image) in await CoveredMenuBarItems.capture(missing) {
                if let item = named.first(where: { $0.windowID == id }) { images[id] = (item.bounds.width, image) }
            }
            for index in named.indices { named[index].image = cachedImage(for: named[index]) }
            if named != items { items = named }
        }
    }

    private func cachedImage(for item: CoveredMenuBarItem) -> NSImage? {
        guard let cached = images[item.windowID], cached.width == item.bounds.width else { return nil }
        return cached.image
    }

    /// Opens the item: clicks it through Accessibility (after moving the island aside when its ears cover it).
    /// Without Accessibility an item under the ears is uncovered for a few seconds; one behind the notch cannot be.
    func open(_ item: CoveredMenuBarItem) {
        let island = IslandService.shared
        if item.cover == .island {
            island.reveal(item, store: .shared)
            return
        }
        if !CoveredMenuBarItems.press(item) { requestAccessibility() }
    }

    func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
    }
}
