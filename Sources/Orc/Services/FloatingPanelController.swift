import AppKit
import SwiftUI

enum WorkspaceChrome {
    static let toolbarHeight: CGFloat = 44
    static let contentColor = dynamic(dark: 0.106, light: 1)
    static let stripColor = dynamic(dark: 0.141, light: 0.88)
    static let pinnedGroupColor = dynamic(dark: 0.227, light: 0.95)
    static let menuColor = dynamic(dark: 0.19, light: 0.98)
    /// A warm red for destructive menu items.
    static let destructiveColor = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.96, green: 0.45, blue: 0.33, alpha: 1) : NSColor(srgbRed: 0.80, green: 0.27, blue: 0.16, alpha: 1)
    })

    private static func dynamic(dark: CGFloat, light: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: value, green: value, blue: value, alpha: 1)
        })
    }

    /// Room the window buttons take at the left of the tab row.
    static let trafficLightsWidth: CGFloat = 78
}

extension Notification.Name {
    /// ⌘W in the workspace window: close the current tab instead of the window.
    static let orcCloseTab = Notification.Name("OrcCloseTab")
}

final class WorkspaceWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    private var lastCloseEvent: TimeInterval = 0

    // Handled here, before the main menu, whose Close item would close the whole window.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            // One key press closes one tab: AppKit can offer the same press again (a web view in focus, a held key), and
            // the second delivery would close another tab or, on the launcher, hide the whole window.
            if event.isARepeat || event.timestamp == lastCloseEvent { return true }
            lastCloseEvent = event.timestamp
            NotificationCenter.default.post(name: .orcCloseTab, object: nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class FloatingPanelController: NSObject, NSWindowDelegate {
    static let shared = FloatingPanelController()

    private static let frameName = "OrcWorkspaceWindow"

    private var panel: WorkspaceWindow?
    var visibleMiniAppID: UUID?

    func showsMiniApp(_ id: UUID) -> Bool { isFrontmost && visibleMiniAppID == id }

    private override init() {}

    func toggle(store: AppStore) {
        if let panel, panel.isVisible, panel.isKeyWindow {
            hide()
        } else {
            show(store: store)
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    /// The workspace window is on screen and Orc is the active app. Not "is the key window": the island panel can take
    /// key status when clicked, which made every other double-click open the app instead of minimising it.
    var isFrontmost: Bool {
        guard let panel else { return false }
        return panel.isVisible && !panel.isMiniaturized && NSApp.isActive && panel.occlusionState.contains(.visible)
    }

    func minimize() {
        panel?.miniaturize(nil)
    }

    func show(store: AppStore) {
        if panel == nil {
            panel = makePanel(store: store)
        }

        guard let panel else { return }
        if panel.isMiniaturized { panel.deminiaturize(nil) }
        // Centre only the first time; after that the saved frame stays.
        if UserDefaults.standard.string(forKey: "NSWindow Frame \(Self.frameName)") == nil { panel.center() }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        centerTrafficLights(in: panel)
    }

    func chooseFolder(store: AppStore, completion: @escaping (String?) -> Void) {
        if panel == nil {
            panel = makePanel(store: store)
        }
        guard let panel else {
            completion(nil)
            return
        }

        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        let openPanel = NSOpenPanel()
        openPanel.canChooseFiles = false
        openPanel.canChooseDirectories = true
        openPanel.allowsMultipleSelection = false
        openPanel.prompt = "Use Folder"
        openPanel.message = "Choose the folder for this task."

        openPanel.beginSheetModal(for: panel) { [weak self, openPanel] response in
            Task { @MainActor in
                let path = response == .OK ? openPanel.url?.path : nil
                self?.bringToFront(store: store)
                completion(path)
            }
        }
    }

    private func bringToFront(store: AppStore) {
        if panel == nil {
            panel = makePanel(store: store)
        }
        panel?.makeKeyAndOrderFront(nil)
        panel?.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makePanel(store: AppStore) -> WorkspaceWindow {
        let panel = WorkspaceWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "Orc"
        // Tabs live in the title bar row, like a browser: no empty bar above them.
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        // The content reaches under the title bar, where AppKit would move the window on any press and steal tab drags.
        // The window is moved only by `WindowDragArea`, the empty part of the tab strip.
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.level = .normal
        panel.collectionBehavior = [.managed, .fullScreenPrimary]
        panel.minSize = NSSize(width: 720, height: 500)
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: FloatingPanelView(store: store))
        // Opens with the size and position it had when it was last closed.
        panel.setFrameAutosaveName(Self.frameName)
        centerTrafficLights(in: panel)
        return panel
    }

    /// Centres the window buttons in the tab row (`WorkspaceChrome.toolbarHeight` points tall).
    private func centerTrafficLights(in window: NSWindow) {
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for kind in kinds {
            guard let button = window.standardWindowButton(kind), let bar = button.superview else { continue }
            var frame = button.frame
            frame.origin.y = bar.bounds.height - (WorkspaceChrome.toolbarHeight + frame.height) / 2
            button.setFrameOrigin(frame.origin)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) { windowDidResize(notification) }

    func windowDidResize(_ notification: Notification) {
        if let window = notification.object as? NSWindow { centerTrafficLights(in: window) }
    }

    func windowDidEndLiveResize(_ notification: Notification) { windowDidResize(notification) }
    func windowDidExitFullScreen(_ notification: Notification) { windowDidResize(notification) }
}

/// Title-bar behaviour for the empty parts of the tab strip: drag moves the window, double-click follows the
/// system setting (zoom by default). The window itself is not movable, so dragging a tab reorders it instead.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        private var grab: NSPoint?

        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                grab = nil
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.miniaturize(nil)
                case "None": break
                default: WindowZoom.toggle(window)
                }
            } else {
                // Where the pointer holds the window, relative to its origin.
                let mouse = NSEvent.mouseLocation
                grab = NSPoint(x: mouse.x - window.frame.origin.x, y: mouse.y - window.frame.origin.y)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let grab, !window.styleMask.contains(.fullScreen) else { return }
            let mouse = NSEvent.mouseLocation
            window.setFrameOrigin(NSPoint(x: mouse.x - grab.x, y: mouse.y - grab.y))
        }

        override func mouseUp(with event: NSEvent) { grab = nil }
    }

    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}

/// Double-click zoom that also works when Orc opens already filling the screen. AppKit's `zoom` returns to the frame the
/// window had before it zoomed, and a window restored at full size has none, so the double-click did nothing.
enum WindowZoom {
    private static let normalFrameKey = "OrcWorkspaceNormalFrame"

    @MainActor static func toggle(_ window: NSWindow) {
        guard let screen = window.screen ?? NSScreen.main, !window.styleMask.contains(.fullScreen) else { return window.zoom(nil) }
        let visible = screen.visibleFrame
        if fills(window.frame, visible) {
            let saved = UserDefaults.standard.string(forKey: normalFrameKey).map(NSRectFromString)
            let normal = saved.flatMap { visible.contains($0) && !fills($0, visible) ? $0 : nil } ?? defaultFrame(in: visible)
            window.setFrame(normal, display: true, animate: true)
        } else {
            UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: normalFrameKey)
            window.setFrame(visible, display: true, animate: true)
        }
    }

    /// Covers the visible screen to within a few points on every side (a restored frame can also run past it).
    private static func fills(_ frame: NSRect, _ visible: NSRect) -> Bool {
        frame.contains(visible.insetBy(dx: 8, dy: 8))
    }

    /// No smaller size known yet: three quarters of the screen, centred.
    private static func defaultFrame(in visible: NSRect) -> NSRect {
        let size = NSSize(width: (visible.width * 0.75).rounded(), height: (visible.height * 0.75).rounded())
        return NSRect(x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded(),
                      width: size.width, height: size.height)
    }
}
