import SwiftUI

struct MenuBarView: View {
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading) {
            Text(statusText)
                .font(.headline)

            Text(store.cliStatus.summary)
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            Button("Show Panel") {
                FloatingPanelController.shared.show(store: store)
            }
            .keyboardShortcut(.space, modifiers: [.control, .option])

            Button("Close Window") {
                FloatingPanelController.shared.hide()
            }

            Button("Clear Chat") {
                store.clearChat()
            }

            SettingsLink()

            Divider()

            Button("Quit Orc") {
                NSApp.terminate(nil)
            }
        }
        .padding(.vertical, 4)
        .frame(width: 260, alignment: .leading)
    }

    private var statusText: String {
        if store.activeTasks.isEmpty {
            return "\(store.queuedTasks.count) queued"
        }
        return "\(store.activeTasks.count) active, \(store.queuedTasks.count) queued"
    }
}
