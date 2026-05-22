import AppKit
import SwiftUI

final class WorkspaceWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class FloatingPanelController: NSObject, NSWindowDelegate {
    static let shared = FloatingPanelController()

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
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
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
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Orc"
        panel.isReleasedWhenClosed = false
        panel.level = .normal
        panel.collectionBehavior = [.managed, .fullScreenPrimary]
        panel.minSize = NSSize(width: 980, height: 680)
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: FloatingPanelView(store: store))
        return panel
    }
}
