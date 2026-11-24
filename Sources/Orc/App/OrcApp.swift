import AppKit
import SwiftUI

@main
struct OrcApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = AppStore.shared
    @StateObject private var updater = AppUpdater.shared

    init() {
        // A new menu bar item goes to the far left of the others, which on a full bar is behind the notch, where
        // macOS hides it. Until the user moves it (⌘-drag, which macOS then remembers), start it near the right:
        // the value is its distance in points from the screen's right edge.
        let key = "NSStatusItem Preferred Position Item-0"
        if UserDefaults.standard.object(forKey: key) == nil { UserDefaults.standard.set(420.0, forKey: key) }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(store: store, updater: updater)
        } label: {
            Label("Orc", systemImage: "square.grid.2x2")
        }
        .menuBarExtraStyle(.menu)

        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { OrcSettings.open(preferApp: true) }.keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Prompts go to CLIs over a pipe; a CLI that quits before reading it must fail that write, not end Orc.
        signal(SIGPIPE, SIG_IGN)
        AppLog.install()
        CursorWatch.install()
        NSApp.setActivationPolicy(.regular)
        if let iconURL = Bundle.main.url(forResource: "Orc", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }
        NotificationService.shared.requestAuthorization()
        AppStore.shared.startActiveAppsMonitoring()
        DeliveryServer.shared.startIfEnabled()
        Task { @MainActor in
            IslandController.shared.install(store: .shared)
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--preview-island-alert") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    _ = await IslandService.shared.ask(
                        title: "Test alert", body: "Preview the menu bar wave and chime.",
                        icon: "sparkles", appID: nil,
                        actions: [.init(id: "done", title: "Done", icon: "checkmark")]
                    )
                }
            }
            if ProcessInfo.processInfo.arguments.contains("--preview-agent-session") {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    let island = IslandService.shared
                    let key = IslandService.sessionPreviewKey
                    var working = IslandContent(icon: "terminal.fill", title: "Codex · Sample session",
                                                subtitle: "Preview in progress", tint: "#83DCF6")
                    working.startedAt = Date()
                    island.update(appID: IslandService.noticesID, key: key, content: working)
                    island.setOpen(true, store: .shared, at: .sessions)
                    try? await Task.sleep(nanoseconds: 8_000_000_000)
                    var completed = IslandContent(icon: "checkmark.circle.fill", title: "Codex · Sample session complete",
                                                  trailing: "0:08", tint: "#83DCF6")
                    completed.level = .attention
                    island.update(appID: IslandService.noticesID, key: key, content: completed)
                }
            }
            #endif
            IslandIngress.shared.start()
            DayTracker.shared.start()
            RivalNotchApps.shared.start()
            SystemHUD.shared.start()
            SystemNotifications.shared.start()
            MenuBarOverflow.shared.start()
        }

        HotKeyService.shared.onHotKey = {
            Task { @MainActor in
                if AppStore.shared.settings.hotKeyEnabled {
                    FloatingPanelController.shared.toggle(store: .shared)
                }
            }
        }
        HotKeyService.shared.registerDefaultHotKey()

        Task { @MainActor in
            FloatingPanelController.shared.show(store: .shared)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Task { @MainActor in
            FloatingPanelController.shared.show(store: .shared)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppStore.shared.resumeAllActiveApps()
        MiniAppBackendService.shared.stopAll()
    }
}
