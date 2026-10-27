import SwiftUI

/// Diagnostic details are secondary; the launcher and Chat need no setup form.
struct SettingsView: View {
    @ObservedObject var store: AppStore
    @State private var runtimeVersion = "Checking…"
    @ObservedObject private var github = GitHubAccountService.shared
    @ObservedObject private var updater = AppUpdater.shared
    @State private var tokenInput = ""
    @ObservedObject private var trash = AppTrash.shared
    @State private var trashError: String?
    @State private var confirmEmpty = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Configuration").font(.title2.weight(.semibold))
                Text("Ready to use. Choose a model directly in the chat composer.")
                    .foregroundStyle(.secondary)
                GroupBox("GitHub") {
                    VStack(alignment: .leading, spacing: 10) {
                        if let user = github.user {
                            LabeledContent("Account", value: user.login)
                            Text("Each app is its own repository. Open an app and use the branch button in the toolbar to create or link its repo, commit what the agent changed and get notified about new versions.")
                                .font(.caption).foregroundStyle(.secondary)
                            Button("Disconnect") { github.disconnect() }
                        } else {
                            Text("Connect GitHub to give each app its own repository.").font(.caption).foregroundStyle(.secondary)
                            if GitHubAccountService.githubCLIAvailable {
                                Button("Connect with GitHub CLI") { Task { await github.connectWithGitHubCLI() } }
                                    .disabled(github.busy)
                            }
                            HStack {
                                SecureField("Personal access token (repo scope)", text: $tokenInput).textFieldStyle(.roundedBorder)
                                Button("Connect") { Task { await github.connect(token: tokenInput); tokenInput = "" } }
                                    .disabled(tokenInput.isEmpty || github.busy)
                            }
                            Link("Create a token on GitHub", destination: URL(string: "https://github.com/settings/tokens/new?scopes=repo&description=Orc")!)
                                .font(.caption)
                            Text("The token is kept in a file only you can read and is never written into a repository.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if let error = github.error { Text(error).font(.caption).foregroundStyle(.red) }
                    }.padding(8)
                }
                GroupBox("Updates") {
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent("Version", value: updater.versionString)
                        if updater.isAvailable {
                            Toggle("Check for updates automatically", isOn: Binding(
                                get: { updater.automaticallyChecks },
                                set: { updater.automaticallyChecks = $0 }
                            ))
                            Button("Check for Updates…") { updater.checkForUpdates() }
                                .disabled(!updater.canCheck)
                        } else {
                            Text("Updates are not configured in this build.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(8)
                }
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
                        ForEach(store.runtimeMiniAppIssues) { issue in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(issue.folderName)
                                    Text(issue.message).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([issue.folderURL]) }
                                Button("Move to Trash", role: .destructive) { store.trashBrokenApp(issue) }
                            }
                        }
                    }.padding(8)
                }
                GroupBox("Trash") {
                    VStack(alignment: .leading, spacing: 10) {
                        if trash.entries.isEmpty {
                            Text("Deleted apps appear here and are removed for good after \(AppTrash.retentionDays) days.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            ForEach(trash.entries) { entry in
                                HStack(spacing: 10) {
                                    Image(systemName: entry.icon).frame(width: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.name)
                                        Text("\(ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file)) · \(trash.daysLeft(entry)) days left")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("Restore") {
                                        do {
                                            try trash.restore(entry)
                                            trashError = nil
                                            store.reloadRuntimeMiniApps(announceInChat: false)
                                        } catch { trashError = error.localizedDescription }
                                    }
                                    Button("Delete", role: .destructive) { trash.delete(entry) }
                                }
                            }
                            HStack {
                                Text("\(trash.entries.count) item\(trash.entries.count == 1 ? "" : "s") · \(ByteCountFormatter.string(fromByteCount: trash.totalBytes, countStyle: .file))")
                                    .font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button("Empty Trash", role: .destructive) { confirmEmpty = true }
                            }
                        }
                        if let trashError { Text(trashError).font(.caption).foregroundStyle(.red) }
                    }.padding(8)
                }
                .confirmationDialog("Permanently delete everything in the trash?", isPresented: $confirmEmpty) {
                    Button("Empty Trash", role: .destructive) { trash.empty() }
                } message: { Text("This cannot be undone.") }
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
