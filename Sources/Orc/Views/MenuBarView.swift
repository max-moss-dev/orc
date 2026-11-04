import SwiftUI

struct MenuBarView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var updater: AppUpdater
    @ObservedObject var overflow = MenuBarOverflow.shared

    var body: some View {
        Text("Orc · \(store.allMiniApps.count) apps")
        Button("Open Apps") {
            FloatingPanelController.shared.show(store: store)
        }
        .keyboardShortcut(.space, modifiers: [.control, .option])
        Button("Configuration…") { OrcSettings.open() }
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheck)
        hiddenItems
        Divider()
        Button("Quit Orc") { NSApp.terminate(nil) }
    }

    /// Other apps' menu bar items the notch or the island hides; choosing one opens it.
    @ViewBuilder private var hiddenItems: some View {
        if !overflow.items.isEmpty {
            Divider()
            Section("Hidden menu bar items") {
                ForEach(overflow.items) { item in
                    Button { overflow.open(item) } label: {
                        if let image = item.image {
                            Label { Text(item.name) } icon: { Image(nsImage: image) }
                        } else if let icon = item.appIcon {
                            Label { Text(item.name) } icon: { Image(nsImage: icon) }
                        } else {
                            Text(item.name)
                        }
                    }
                }
            }
            if !overflow.canShowIcons {
                Button("Show Item Icons (Screen Recording)…") { overflow.requestScreenRecording() }
            }
            if !overflow.canClick {
                Button("Name and Open Items (Accessibility)…") { overflow.requestAccessibility() }
            }
        }
    }
}
