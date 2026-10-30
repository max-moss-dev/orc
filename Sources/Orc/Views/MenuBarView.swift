import SwiftUI

struct MenuBarView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var updater: AppUpdater

    var body: some View {
        Text("Orc · \(store.allMiniApps.count) apps")
        Button("Open Apps") {
            FloatingPanelController.shared.show(store: store)
        }
        .keyboardShortcut(.space, modifiers: [.control, .option])
        Button("Configuration…") { OrcSettings.open() }
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheck)
        Divider()
        Button("Quit Orc") { NSApp.terminate(nil) }
    }
}
