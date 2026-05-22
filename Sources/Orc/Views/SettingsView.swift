import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: AppStore

    var body: some View {
        TabView {
            general
                .tabItem {
                    Label("Models", systemImage: "slider.horizontal.3")
                }

            workers
                .tabItem {
                    Label("Connections", systemImage: "terminal")
                }

            projects
                .tabItem {
                    Label("Projects", systemImage: "folder")
                }

            memory
                .tabItem {
                    Label("Memory", systemImage: "brain")
                }

            miniApps
                .tabItem {
                    Label("Mini Apps", systemImage: "square.grid.2x2")
                }
        }
        .padding(20)
    }

    private var general: some View {
        Form {
            Section("Chat") {
                Picker("Provider", selection: chatProviderBinding) {
                    ForEach(WorkerKind.allCases) { worker in
                        providerOptionLabel(for: worker).tag(worker)
                    }
                }

                Picker("Model", selection: chatModelBinding) {
                    ForEach(chatModelOptions, id: \.self) { model in
                        Text(model).tag(model)
                    }
                }

                Text("Fast path. Use smaller/faster model here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Tasks") {
                Picker("Provider", selection: taskProviderBinding) {
                    ForEach(WorkerKind.allCases) { worker in
                        providerOptionLabel(for: worker).tag(worker)
                    }
                }

                Picker("Model", selection: taskModelBinding) {
                    ForEach(taskModelOptions, id: \.self) { model in
                        Text(model).tag(model)
                    }
                }

                Text("Heavy path. Use stronger model here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Provider status") {
                ForEach(WorkerKind.allCases) { worker in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(worker.displayName) — \(worker.providerName)")
                            Text(providerPath(for: worker))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }

                        Spacer()

                        Text(providerStatusText(for: worker))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(providerIsAvailable(worker) ? .green : .orange)
                    }
                }
            }

            Section("App") {
                Stepper(
                    "Concurrent workers: \(store.settings.maxConcurrentWorkers)",
                    value: $store.settings.maxConcurrentWorkers,
                    in: 1...3
                )

                Toggle("Global hotkey Control-Option-Space", isOn: $store.settings.hotKeyEnabled)
                Toggle("Notifications", isOn: $store.settings.notificationsEnabled)

                Text(store.cliStatus.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var workers: some View {
        Form {
            Section("Codex") {
                TextField("Path", text: $store.settings.codexPath)
                    .textFieldStyle(.roundedBorder)
                Picker("Sandbox", selection: codexSandboxModeBinding) {
                    ForEach(CodexSandboxMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Button("Open Codex Login") {
                    launchTerminal(command: "\(store.settings.codexPath) login")
                }
            }

            Section("Claude") {
                TextField("Path", text: $store.settings.claudePath)
                    .textFieldStyle(.roundedBorder)
                Button("Open Claude Login") {
                    launchTerminal(command: "\(store.settings.claudePath) auth login")
                }
            }

            Section("Gemini") {
                TextField("Path", text: geminiPathBinding)
                    .textFieldStyle(.roundedBorder)
                Button("Open Gemini Login") {
                    launchTerminal(command: "\(store.settings.geminiPath ?? AppSettings.defaultGeminiPath) auth login")
                }
            }

            Section {
                Button("Check Paths") {
                    store.refreshCLIStatus()
                }
            }
        }
    }

    private var codexSandboxModeBinding: Binding<CodexSandboxMode> {
        Binding {
            store.settings.codexSandboxMode ?? .dangerFullAccess
        } set: { value in
            store.settings.codexSandboxMode = value
        }
    }

    private var geminiPathBinding: Binding<String> {
        Binding {
            store.settings.geminiPath ?? AppSettings.defaultGeminiPath
        } set: { value in
            store.settings.geminiPath = value
        }
    }

    private var chatProviderBinding: Binding<WorkerKind> {
        Binding {
            store.settings.chatWorker ?? .codex
        } set: { value in
            store.settings.chatWorker = value
            store.settings.chatProvider = value.providerName
            store.settings.chatModel = defaultChatModel(for: value)
            store.settings.orchestratorWorker = value
            store.settings.orchestratorProvider = value.providerName
            store.settings.orchestratorModel = defaultChatModel(for: value)
        }
    }

    private var chatModelBinding: Binding<String> {
        Binding {
            let worker = store.settings.chatWorker ?? .codex
            return store.settings.chatModel ?? defaultChatModel(for: worker)
        } set: { value in
            store.settings.chatModel = value
            store.settings.orchestratorModel = value
        }
    }

    private var taskProviderBinding: Binding<WorkerKind> {
        Binding {
            store.settings.taskWorker ?? .codex
        } set: { value in
            store.settings.taskWorker = value
            store.settings.preferredWorker = value
            store.settings.taskProvider = value.providerName
            store.settings.taskModel = defaultTaskModel(for: value)
        }
    }

    private var taskModelBinding: Binding<String> {
        Binding {
            let worker = store.settings.taskWorker ?? .codex
            return store.settings.taskModel ?? defaultTaskModel(for: worker)
        } set: { value in
            store.settings.taskModel = value
        }
    }

    private var chatModelOptions: [String] {
        modelOptions(
            for: store.settings.chatWorker ?? .codex,
            current: store.settings.chatModel,
            purpose: .chat
        )
    }

    private var taskModelOptions: [String] {
        modelOptions(
            for: store.settings.taskWorker ?? .codex,
            current: store.settings.taskModel,
            purpose: .task
        )
    }

    private enum ModelPurpose {
        case chat
        case task
    }

    @ViewBuilder
    private func providerOptionLabel(for worker: WorkerKind) -> some View {
        Text("\(worker.displayName) — \(worker.providerName)\(providerIsAvailable(worker) ? "" : " (missing)")")
    }

    private func providerIsAvailable(_ worker: WorkerKind) -> Bool {
        switch worker {
        case .codex:
            store.cliStatus.codexExists
        case .claude:
            store.cliStatus.claudeExists
        case .gemini:
            store.cliStatus.geminiExists
        }
    }

    private func providerStatusText(for worker: WorkerKind) -> String {
        providerIsAvailable(worker) ? "working" : "missing"
    }

    private func providerPath(for worker: WorkerKind) -> String {
        switch worker {
        case .codex:
            store.settings.codexPath
        case .claude:
            store.settings.claudePath
        case .gemini:
            store.settings.geminiPath ?? AppSettings.defaultGeminiPath
        }
    }

    private func defaultChatModel(for worker: WorkerKind) -> String {
        switch worker {
        case .codex:
            store.settings.codexModel ?? AppSettings.defaultCodexModel
        case .claude:
            store.settings.claudeModel ?? AppSettings.defaultClaudeModel
        case .gemini:
            AppSettings.defaultGeminiChatModel
        }
    }

    private func defaultTaskModel(for worker: WorkerKind) -> String {
        switch worker {
        case .codex:
            store.settings.codexModel ?? AppSettings.defaultCodexModel
        case .claude:
            store.settings.claudeModel ?? AppSettings.defaultClaudeModel
        case .gemini:
            store.settings.geminiModel ?? AppSettings.defaultGeminiTaskModel
        }
    }

    private func modelOptions(for worker: WorkerKind, current: String?, purpose: ModelPurpose) -> [String] {
        let base = purpose == .chat ? worker.chatModelOptions : worker.taskModelOptions
        let trimmed = current?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            return base
        }
        if base.contains(trimmed) {
            return base
        }
        return [trimmed] + base
    }

    private var projects: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button {
                    store.addProjectFolder()
                } label: {
                    Label("Add Folder", systemImage: "folder.badge.plus")
                }

                Spacer()
            }

            List {
                ForEach(store.settings.projectPaths, id: \.self) { path in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(URL(fileURLWithPath: path).lastPathComponent)
                            Text(path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if store.settings.selectedProjectPath == path {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                        Button {
                            store.settings.selectedProjectPath = path
                        } label: {
                            Image(systemName: "scope")
                        }
                        .help("Use for new tasks")

                        Button(role: .destructive) {
                            store.removeProjectFolder(path)
                        } label: {
                            Image(systemName: "trash")
                        }
                    }
                }
            }
        }
    }

    private var memory: some View {
        MemorySettingsView(store: store)
    }

    private var miniApps: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Mini Apps")
                        .font(.headline)
                    Text("Built-ins stay native. Runtime apps load from App Support manifests without rebuilding Orc.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    store.addMiniApp()
                } label: {
                    Label("Prompt", systemImage: "plus")
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Runtime apps folder")
                    .font(.subheadline.weight(.semibold))
                Text(store.runtimeMiniAppsPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

                HStack {
                    Button {
                        store.reloadRuntimeMiniApps()
                    } label: {
                        Label("Reload Apps", systemImage: "arrow.clockwise")
                    }

                    Button {
                        store.openRuntimeMiniAppsFolder()
                    } label: {
                        Label("Open Folder", systemImage: "folder")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if let status = store.runtimeMiniAppsStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !store.runtimeMiniAppIssues.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Runtime manifest issues")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(store.runtimeMiniAppIssues) { issue in
                            Text("• \(issue.fileName): \(issue.message)")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
            .padding(12)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))

            List {
                ForEach(store.settings.miniApps ?? []) { miniApp in
                    MiniAppEditor(miniApp: miniApp, store: store)
                }
            }
        }
    }

    private func launchTerminal(command: String) {
        let escaped = command.replacingOccurrences(of: "\"", with: "\\\"")
        let script = """
        tell application "Terminal"
            activate
            do script "\(escaped)"
        end tell
        """
        NSAppleScript(source: script)?.executeAndReturnError(nil)
    }
}

private struct MiniAppEditor: View {
    var miniApp: MiniAppDefinition
    @ObservedObject var store: AppStore

    var body: some View {
        if isBuiltIn {
            HStack {
                Label(miniApp.name, systemImage: builtInIcon)
                    .font(.headline)
                Spacer()
                Text("Built in")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
        } else {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Name", text: binding(\.name))
                    .textFieldStyle(.roundedBorder)
                Button(role: .destructive) {
                    store.removeMiniApp(miniApp)
                } label: {
                    Image(systemName: "trash")
                }
                .help("Remove Mini App")
            }

            TextField("Description", text: binding(\.details))
                .textFieldStyle(.roundedBorder)

            TextField("Prompt template. Use {{input}} for composer text.", text: binding(\.promptTemplate), axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)

            HStack {
                Picker("Worker", selection: workerBinding) {
                    ForEach(WorkerKind.allCases) { worker in
                        Text(worker.displayName).tag(worker)
                    }
                }
                TextField("Model", text: binding(\.model))
                    .textFieldStyle(.roundedBorder)
                TextField("Provider", text: binding(\.provider))
                    .textFieldStyle(.roundedBorder)
            }

            HStack {
                TextField("Project folder override", text: binding(\.projectPath))
                    .textFieldStyle(.roundedBorder)
                Button {
                    chooseFolder()
                } label: {
                    Image(systemName: "folder")
                }
                .help("Choose Folder")
            }
        }
        .padding(.vertical, 8)
        }
    }

    private var builtInIcon: String {
        let explicit = miniApp.icon.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicit.isEmpty {
            return explicit
        }
        switch miniApp.kind {
        case "clipboardHistory":
            return "doc.on.clipboard"
        case "activeApps":
            return "macwindow.badge.plus"
        case "musicPlayer":
            return "music.note"
        case "imageMinifier":
            return "photo"
        case "socialDownloader":
            return "arrow.down.circle"
        default:
            return "sparkles"
        }
    }

    private var isBuiltIn: Bool {
        miniApp.source == .builtIn
    }

    private func binding(_ keyPath: WritableKeyPath<MiniAppDefinition, String>) -> Binding<String> {
        Binding {
            miniApp[keyPath: keyPath]
        } set: { value in
            var updated = miniApp
            updated[keyPath: keyPath] = value
            store.updateMiniApp(updated)
        }
    }

    private var workerBinding: Binding<WorkerKind> {
        Binding {
            miniApp.worker
        } set: { value in
            var updated = miniApp
            updated.worker = value
            store.updateMiniApp(updated)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        var updated = miniApp
        updated.projectPath = url.path
        store.updateMiniApp(updated)
    }
}

private struct MemorySettingsView: View {
    @ObservedObject var store: AppStore
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Orchestrator Memory")
                        .font(.headline)
                    Text("\(store.orchestratorMemory.count) task traces")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            TextField("Search task memory", text: $query)
                .textFieldStyle(.roundedBorder)

            List {
                ForEach(store.searchMemory(query)) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(entry.title)
                                .font(.body)
                                .lineLimit(1)
                            Spacer()
                            Text(entry.status.displayName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        if !entry.resultSummary.isEmpty {
                            Text(entry.resultSummary)
                                .font(.caption)
                                .lineLimit(2)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }

                        Text("\(entry.worker.displayName) / \(entry.model.isEmpty ? "default model" : entry.model)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                }
            }
            .overlay {
                if store.orchestratorMemory.isEmpty {
                    ContentUnavailableView(
                        "No Memory Yet",
                        systemImage: "brain",
                        description: Text("Finished worker tasks will leave searchable traces here.")
                    )
                }
            }
        }
    }
}
