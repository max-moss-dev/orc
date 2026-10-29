import SwiftUI

/// Diagnostic details are secondary; the launcher and Chat need no setup form.
struct SettingsView: View {
    @ObservedObject var store: AppStore
    @State private var status: ChatEngineStatus?
    @ObservedObject private var runs = ChatRunMonitor.shared
    @ObservedObject private var github = GitHubAccountService.shared
    @ObservedObject private var updater = AppUpdater.shared
    @State private var tokenInput = ""
    @ObservedObject private var trash = AppTrash.shared
    @State private var trashError: String?
    @State private var confirmEmpty = false
    @State private var customGuide = DesignGuide.hasOverride

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Configuration").font(.title2.weight(.semibold))
                Text("Ready to use. Choose the Chat engine here and the model directly in the chat composer.")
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
                        Divider()
                        Toggle("Write commit messages with AI", isOn: Binding(
                            get: { store.settings.aiCommitMessages ?? true },
                            set: { store.setAICommitMessages($0) }
                        ))
                        Text("When you commit with an empty message, the staged changes are sent to the selected Chat engine to write it, after the secret scan passed.")
                            .font(.caption).foregroundStyle(.secondary)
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
                        Picker("Engine", selection: Binding(get: { engine }, set: { store.setChatWorker($0) })) {
                            ForEach(WorkerKind.allCases) { Text($0.chatName).tag($0) }
                        }
                        .disabled(runs.busy)
                        .help(runs.busy ? "Wait for the running reply to finish." : "The CLI that answers in Chat.")
                        LabeledContent("Default model", value: engine.chatModels.first { $0.id == engine.defaultChatModel }?.name ?? engine.defaultChatModel)
                        LabeledContent("Version", value: status?.version ?? (status == nil ? "Checking…" : "Unavailable"))
                        LabeledContent("Sign-in", value: signInText)
                        LabeledContent("Context", value: "Most recent 24 messages")
                        Text(status?.executable ?? "\(engine.chatName) was not found.").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        if let hint = hint { Text(hint).font(.caption).foregroundStyle(.orange) }
                        Link("\(engine.chatName) documentation", destination: engine.documentationURL)
                    }.padding(8)
                }
                GroupBox("Design guide") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Give the agent a design guide when it builds or edits apps", isOn: Binding(
                            get: { store.settings.designGuideEnabled ?? true },
                            set: { store.setDesignGuideEnabled($0) }
                        ))
                        Text("Calm colour, restrained motion, light and dark themes. What you ask for in a message always wins; the guide only fills what you did not mention.")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button(customGuide ? "Edit your guide" : "Customize…") {
                                if !DesignGuide.hasOverride {
                                    try? DesignGuide.builtIn.write(to: DesignGuide.overrideURL, atomically: true, encoding: .utf8)
                                }
                                customGuide = DesignGuide.hasOverride
                                NSWorkspace.shared.open(DesignGuide.overrideURL)
                            }
                            if customGuide {
                                Button("Reset to default") {
                                    let backup = DesignGuide.overrideURL.deletingLastPathComponent().appendingPathComponent("DESIGN.previous.md")
                                    try? FileManager.default.removeItem(at: backup)
                                    try? FileManager.default.moveItem(at: DesignGuide.overrideURL, to: backup)
                                    customGuide = DesignGuide.hasOverride
                                }
                            }
                        }
                        Text(customGuide ? "Using \(DesignGuide.overrideURL.path)" : "Using the built-in guide.")
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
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
        .task(id: engine) {
            status = nil
            status = await engine.chatStatus()
        }
    }

    private var engine: WorkerKind {
        WorkerKind.chatEngine(chosen: store.settings.chatWorker) { $0.chatExecutable != nil }
    }

    private var signInText: String {
        switch status?.login {
        case .signedIn: "Signed in"
        case .signedOut: "Not signed in"
        case .unknown, nil: status == nil ? "Checking…" : "Unknown"
        }
    }

    private var hint: String? {
        guard let status else { return nil }
        if status.executable == nil { return engine.installHint }
        return status.login == .signedOut ? engine.loginHint : nil
    }
}
