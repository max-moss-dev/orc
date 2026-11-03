import AppKit
import ApplicationServices

/// Menu bar items of other apps that the island's ears cover. The island lists them in a menu; choosing one hides the
/// ears for a few seconds so the real item can be clicked, and clicks it too when Orc has Accessibility access.
struct CoveredMenuBarItem: Identifiable, Equatable {
    /// Global Quartz coordinates (top-left origin), as the window server reports them.
    let bounds: CGRect
    var name: String
    /// The app that owns the item, when known. Since macOS 26 every item's window belongs to Control Center, so this
    /// comes from the window name or from Accessibility, not from the window owner.
    var appPID: pid_t?
    var id: Int { Int(bounds.minX) }

    /// The owning app's icon at menu size.
    var icon: NSImage? {
        guard let appPID, let image = NSRunningApplication(processIdentifier: appPID)?.icon?.copy() as? NSImage else { return nil }
        image.size = NSSize(width: 16, height: 16)
        return image
    }
}

@MainActor
enum CoveredMenuBarItems {
    /// Status item windows that overlap `rect` (Cocoa screen coordinates, bottom-left origin), left to right.
    static func items(overlapping rect: NSRect) -> [CoveredMenuBarItem] {
        guard let primary = NSScreen.screens.first?.frame else { return [] }
        // Quartz puts the origin at the top left of the primary screen.
        let quartz = CGRect(x: rect.minX, y: primary.maxY - rect.maxY, width: rect.width, height: rect.height)
        let own = ProcessInfo.processInfo.processIdentifier
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let apps = NSWorkspace.shared.runningApplications
        var unnamed = 0
        return windows.compactMap { info -> (CGRect, String?)? in
            guard info[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.statusWindow)),
                  info[kCGWindowOwnerPID as String] as? pid_t != own,
                  let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo),
                  bounds.width < 400, bounds.intersects(quartz) else { return nil }
            return (bounds, info[kCGWindowName as String] as? String)
        }
        .sorted { $0.0.minX < $1.0.minX }
        .map { bounds, windowName in
            var item = describe(windowName: windowName, bounds: bounds, apps: apps)
            if item.name.isEmpty { unnamed += 1; item.name = "Menu bar item \(unnamed)" }
            return item
        }
    }

    /// A name from the window title, which macOS gives only with Screen Recording access: an app's bundle id
    /// ("info.eurocomp.TimingHelper.mainStatusItem"), a system extra ("com.apple.menuextra.vpn", "Battery"), or "Item-0".
    private static func describe(windowName: String?, bounds: CGRect, apps: [NSRunningApplication]) -> CoveredMenuBarItem {
        guard let title = windowName, !title.isEmpty, !title.hasPrefix("Item-") else { return CoveredMenuBarItem(bounds: bounds, name: "") }
        if let app = apps.first(where: { app in app.bundleIdentifier.map { title == $0 || title.hasPrefix($0 + ".") } ?? false }) {
            return CoveredMenuBarItem(bounds: bounds, name: app.localizedName ?? title, appPID: app.processIdentifier)
        }
        if title.hasPrefix("com.apple.menuextra.") {
            return CoveredMenuBarItem(bounds: bounds, name: String(title.dropFirst("com.apple.menuextra.".count)).capitalized)
        }
        return CoveredMenuBarItem(bounds: bounds, name: title)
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
                for (_, point) in extras(of: pid) {
                    guard let index = found.firstIndex(where: { abs($0.bounds.minX - point.x) < 4 }) else { continue }
                    found[index].name = name
                    found[index].appPID = pid
                }
            }
            return found
        }.value
    }

    /// Clicks the item through Accessibility. False when Orc is not trusted or the item's app is unknown.
    static func press(_ item: CoveredMenuBarItem) -> Bool {
        guard AXIsProcessTrusted(), let pid = item.appPID else { return false }
        guard let extra = extras(of: pid).first(where: { abs($0.1.x - item.bounds.minX) < 4 })?.0 else { return false }
        return AXUIElementPerformAction(extra, kAXPressAction as CFString) == .success
    }

    /// The app's menu bar extras and their positions.
    private nonisolated static func extras(of pid: pid_t) -> [(AXUIElement, CGPoint)] {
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
            return (child, point)
        }
    }
}
