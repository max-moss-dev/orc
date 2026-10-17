import AppKit
import SwiftUI

@main
struct OrcApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = AppStore.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(store: store)
        } label: {
            Label("Orc", systemImage: "square.grid.2x2")
        }
        .menuBarExtraStyle(.menu)

        Settings {
            SettingsView(store: store)
                .frame(width: 620, height: 520)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppLog.install()
        NSApp.setActivationPolicy(.regular)
        if let iconURL = Bundle.main.url(forResource: "Orc", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }
        NotificationService.shared.requestAuthorization()
        AppStore.shared.startClipboardHistoryMonitoring()
        AppStore.shared.startActiveAppsMonitoring()
        AppStore.shared.startMusicLibraryMonitoring()
        DeliveryServer.shared.startIfEnabled()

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
