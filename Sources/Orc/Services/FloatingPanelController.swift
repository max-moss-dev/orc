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

    // Handled here, before the main menu, whose Close item would close the whole window.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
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

    func show(store: AppStore) {
        if panel == nil {
            panel = makePanel(store: store)
        }

        guard let panel else { return }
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
                default: window.zoom(nil)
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
