import SwiftUI

struct MenuBarView: View {
    @ObservedObject var store: AppStore

    var body: some View {
        Text("Orc · \(store.allMiniApps.count) apps")
        Button("Open Apps") {
            FloatingPanelController.shared.show(store: store)
        }
        .keyboardShortcut(.space, modifiers: [.control, .option])
        CompatSettingsLink { Text("Configuration…") }
        Divider()
        Button("Quit Orc") { NSApp.terminate(nil) }
    }
}
