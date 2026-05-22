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
            Label("Orc", systemImage: store.activeTasks.isEmpty ? "sparkles" : "bolt.fill")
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
        NSApp.setActivationPolicy(.regular)
        NotificationService.shared.requestAuthorization()
        AppStore.shared.startClipboardHistoryMonitoring()
        AppStore.shared.startActiveAppsMonitoring()
        AppStore.shared.startMusicLibraryMonitoring()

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

    func applicationWillTerminate(_ notification: Notification) {
        AppStore.shared.resumeAllActiveApps()
    }
}
