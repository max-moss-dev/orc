import SwiftUI

/// Diagnostic details are secondary; the launcher and Chat need no setup form.
struct SettingsView: View {
    @ObservedObject var store: AppStore
    @State private var runtimeVersion = "Checking…"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Configuration").font(.title2.weight(.semibold))
                Text("Ready to use. Choose a model directly in the chat composer.")
                    .foregroundStyle(.secondary)
                GroupBox("Chat") {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent("Provider", value: "OpenAI · Codex")
                        LabeledContent("Default model", value: ChatConfiguration.model)
                        LabeledContent("Runtime", value: runtimeVersion)
                        LabeledContent("Authentication", value: "Existing Codex / ChatGPT login")
                        LabeledContent("Model verified", value: ChatConfiguration.verifiedOn)
                        LabeledContent("Context", value: "Most recent 24 messages")
                        Text(ChatConfiguration.executable).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        Text("Uses the CLI bundled with Codex when installed, so app updates also update the chat runtime.")
                            .font(.caption).foregroundStyle(.secondary)
                        Link("Model documentation", destination: URL(string: "https://developers.openai.com/api/docs/models/gpt-6.1-sol")!)
                        Text("If authentication expires, run codex login in Terminal.").font(.caption).foregroundStyle(.secondary)
                    }.padding(8)
                }
                GroupBox("Apps") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(store.runtimeMiniAppsPath).font(.caption).textSelection(.enabled)
                        HStack {
                            Button("Open Apps Folder") { store.openRuntimeMiniAppsFolder() }
                            Button("Reload Apps") { store.reloadRuntimeMiniApps(announceInChat: false) }
                        }
                        if !store.deletedMiniAppIDs.isEmpty {
                            Button("Restore Deleted Apps (\(store.deletedMiniAppIDs.count))") { store.restoreDeletedMiniApps() }
                        }
                        ForEach(store.runtimeMiniAppIssues) { issue in
                            Text("\(issue.fileName): \(issue.message)").font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(8)
                }
                Text("⌘K opens the launcher · Control-Tab switches open apps")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(28)
        }
        .task {
            runtimeVersion = await Task.detached {
                let process = Process()
                let pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: ChatConfiguration.executable)
                process.arguments = ["--version"]
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Unavailable"
                } catch { return "Codex is not installed" }
            }.value
        }
    }
}
