import SwiftUI

/// The pages of Settings, listed as sub-tabs in the popup.
enum SettingsSection: String, CaseIterable, Identifiable {
    case chat, design, apps, zones, island, github, connectors, updates, trash

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chat: "Chat"
        case .design: "Design"
        case .apps: "Apps"
        case .zones: "Zones"
        case .island: "Island"
        case .github: "GitHub"
        case .connectors: "Connectors"
        case .updates: "Updates"
        case .trash: "Trash"
        }
    }

    var icon: String {
        switch self {
        case .chat: "bubble.left.and.bubble.right"
        case .design: "paintpalette"
        case .apps: "square.grid.2x2"
        case .zones: "rectangle.3.group"
        case .island: "capsule.tophalf.filled"
        case .github: "person.crop.circle"
        case .connectors: "link"
        case .updates: "arrow.triangle.2.circlepath"
        case .trash: "trash"
        }
    }
}

/// Orc's settings, shown in the popup. Each group is a card, like the versions sidebar. Each group is a card, like the versions sidebar.
struct SettingsView: View {
    @ObservedObject var store: AppStore
    /// Inside the popup: no background of its own.
    var embedded = false
    /// The page to show; nil shows every page one after another.
    var section: SettingsSection?
    @ObservedObject private var health = ChatEngineHealth.shared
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
                VStack(alignment: .leading, spacing: 6) {
                    Text(section?.title ?? "Settings").font(.system(size: 22, weight: .semibold, design: .rounded))
                    if section == nil || section == .chat {
                        Text("Ready to use. Choose the Chat engine here and the model directly in the chat composer.")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }
                if section == nil || section == .github { githubSection }
                if section == nil || section == .connectors { ConnectorsSettingsView(store: store) }
                if section == nil || section == .updates { updatesSection }
                if section == nil || section == .chat { chatSection }
                if section == nil || section == .design {
                    designGuideSection
                    designSystemSection
                    agentSkillsSection
                }
                if section == nil || section == .apps { appsSection }
                if section == nil || section == .zones { zonesSection }
                if section == nil || section == .island { islandSection }
                if section == nil || section == .trash { trashSection }
                Text("⌘K opens the launcher · Control-Tab switches open apps · ⌘, opens settings")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 28).padding(.vertical, 28)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(embedded ? Color.clear : WorkspaceChrome.contentColor)
        .task(id: engine) { await health.refresh() }
    }

    // MARK: Building blocks

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            OrcSectionTitle(title).padding(.leading, 4)
            VStack(alignment: .leading, spacing: 12, content: content).modifier(OrcCard())
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .font(.system(size: 13))
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func toggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn).toggleStyle(OrcCheckboxStyle())
    }

    private var divider: some View { Divider().opacity(0.6) }

    // MARK: Sections

    private var githubSection: some View {
        section("GitHub") {
            if let user = github.user {
                row("Account", user.login)
                note("Each app is its own repository. Open an app and use the branch button in the toolbar to create or link its repo, commit what the agent changed and get notified about new versions.")
                Button("Disconnect") { github.disconnect() }.buttonStyle(SecondaryButtonStyle())
            } else {
                note("Connect GitHub to give each app its own repository.")
                if GitHubAccountService.githubCLIAvailable {
                    Button("Connect with GitHub CLI") { Task { await github.connectWithGitHubCLI() } }
                        .buttonStyle(PrimaryButtonStyle(compact: true)).disabled(github.busy)
                }
                HStack(spacing: 10) {
                    SecureField("Personal access token (repo scope)", text: $tokenInput).modifier(OrcInsetField())
                    if GitHubAccountService.githubCLIAvailable {
                        Button("Connect") { Task { await github.connect(token: tokenInput); tokenInput = "" } }
                            .buttonStyle(SecondaryButtonStyle()).disabled(tokenInput.isEmpty || github.busy)
                    } else {
                        Button("Connect") { Task { await github.connect(token: tokenInput); tokenInput = "" } }
                            .buttonStyle(PrimaryButtonStyle(compact: true)).disabled(tokenInput.isEmpty || github.busy)
                    }
                }
                Link("Create a token on GitHub", destination: URL(string: "https://github.com/settings/tokens/new?scopes=repo&description=Orc")!)
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                note("The token is kept in a file only you can read and is never written into a repository.")
            }
            divider
            toggle("Write commit messages with AI", isOn: Binding(
                get: { store.settings.aiCommitMessages ?? true },
                set: { store.setAICommitMessages($0) }
            ))
            note("When you commit with an empty message, the staged changes are sent to the selected Chat engine to write it, after the secret scan passed.")
            if let error = github.error { Text(error).font(.system(size: 12)).foregroundStyle(WorkspaceChrome.destructiveColor) }
        }
    }

    private var updatesSection: some View {
        section("Updates") {
            row("Version", updater.versionString)
            if updater.isAvailable {
                toggle("Check for updates automatically", isOn: Binding(
                    get: { updater.automaticallyChecks },
                    set: { updater.automaticallyChecks = $0 }
                ))
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .buttonStyle(PrimaryButtonStyle(compact: true)).disabled(!updater.canCheck)
            } else {
                note("Updates are not configured in this build.")
            }
        }
    }

    private var chatSection: some View {
        section("Chat") {
            HStack {
                Text("Engine").font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Picker("Engine", selection: Binding(get: { engine }, set: { store.setChatWorker($0) })) {
                    ForEach(WorkerKind.allCases) { kind in
                        let problem = health.problem(for: kind)
                        Text(kind.chatName + (problem == .notInstalled ? " · not installed" : problem == .signedOut ? " · not signed in" : "")).tag(kind)
                    }
                }
                .labelsHidden().fixedSize()
                .help("The CLI that answers in Chat. A reply that is already running keeps its engine.")
            }
            HStack {
                Text("Default model").font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Picker("Default model", selection: Binding(get: { defaultModel }, set: { store.setDefaultChatModel($0, for: engine) })) {
                    ForEach(models) { Text($0.name).tag($0.id) }
                }
                .labelsHidden().fixedSize()
            }
            HStack {
                Text("Default effort").font(.system(size: 13)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Picker("Default effort", selection: Binding(get: { defaultEffort }, set: { store.setDefaultChatEffort($0, for: engine) })) {
                    ForEach(effortLevels, id: \.self) { Text(WorkerKind.effortName($0)).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            note("New chats start with this model and effort. You can still change them per chat in the composer.")
            toggle("Let Chat propose shell commands", isOn: Binding(
                get: { store.settings.chatShellEnabled ?? false },
                set: { store.setChatShellEnabled($0) }
            ))
            note("Off by default. When on, Chat can ask to run a command: you see exactly what it is and approve or deny each one. Approved commands run in the app's folder with a 2 minute limit, and Chat gets the output.")
            row("Version", status?.version ?? (status == nil ? "Checking…" : "Unavailable"))
            row("Sign-in", signInText)
            row("Context", "Most recent 24 messages")
            if let problem = health.problem(for: engine) {
                EngineProblemView(engine: engine, problem: problem)
            } else if let path = status?.executable {
                note(path).textSelection(.enabled)
            }
            Link("\(engine.chatName) documentation", destination: engine.documentationURL)
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    private var designGuideSection: some View {
        section("Design guide") {
            toggle("Give the agent a design guide when it builds or edits apps", isOn: Binding(
                get: { store.settings.designGuideEnabled ?? true },
                set: { store.setDesignGuideEnabled($0) }
            ))
            note("Calm colour, restrained motion, light and dark themes. What you ask for in a message always wins; the guide only fills what you did not mention.")
            WrapLayout {
                Button(customGuide ? "Edit your guide" : "Customize…") {
                    if !DesignGuide.hasOverride {
                        try? DesignGuide.builtIn.write(to: DesignGuide.overrideURL, atomically: true, encoding: .utf8)
                    }
                    customGuide = DesignGuide.hasOverride
                    NSWorkspace.shared.open(DesignGuide.overrideURL)
                }
                .buttonStyle(PrimaryButtonStyle(compact: true))
                if customGuide {
                    Button("Reset to default") {
                        let backup = DesignGuide.overrideURL.deletingLastPathComponent().appendingPathComponent("DESIGN.previous.md")
                        try? FileManager.default.removeItem(at: backup)
                        try? FileManager.default.moveItem(at: DesignGuide.overrideURL, to: backup)
                        customGuide = DesignGuide.hasOverride
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
            }
            note(customGuide ? "Using \(DesignGuide.overrideURL.path)" : "Using the built-in guide.").textSelection(.enabled)
        }
    }

    private var designSystemSection: some View {
        section("Design system") {
            note("The look the agent builds apps in, whichever engine or model answers. Condensed from awesome-design-md (MIT); it copies the style, never a brand's logo or text.")
            let current = store.settings.designSystemID
            WrapLayout {
                choice("None", selected: current == nil, help: "Use the built-in guide only") { store.setDesignSystem(nil) }
                ForEach(DesignSystem.catalog) { system in
                    choice(system.name, selected: current == system.id, help: system.mood) { store.setDesignSystem(system.id) }
                }
            }
            note(DesignSystem.find(current)?.mood ?? "No system chosen: the built-in guide decides.")
        }
    }

    @ViewBuilder
    private func choice(_ title: String, selected: Bool, help: String, action: @escaping () -> Void) -> some View {
        if selected {
            Button(title, action: action).buttonStyle(PrimaryButtonStyle(compact: true)).help(help)
        } else {
            Button(title, action: action).buttonStyle(SecondaryButtonStyle()).help(help)
        }
    }

    private var agentSkillsSection: some View {
        section("UI skills") {
            note("Know-how added to the agent's prompt for any engine: motion, modern polish, accessibility and more. Turned off by the design guide switch above.")
            ForEach(AgentSkill.catalog) { skill in
                toggle(skill.name, isOn: Binding(
                    get: { (store.settings.agentSkillIDs ?? AgentSkill.defaultIDs).contains(skill.id) },
                    set: { store.setAgentSkill(skill.id, enabled: $0) }
                ))
                note(skill.summary)
            }
        }
    }

    private var zonesSection: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(SurfaceZone.allCases, id: \.self) { zone in
                let apps = store.allMiniApps.filter { $0.runtimeFolderPath != nil && $0.runtimeWebManifest?.surface(zone) != nil }
                section(zone.title) {
                    HStack(spacing: 8) {
                        Image(systemName: zone.icon).foregroundStyle(.secondary)
                        Text(zone.blurb).font(.system(size: 13))
                    }
                    WrapLayout {
                        ForEach(DeliveryTarget.allCases, id: \.self) { device in
                            let support = zone.support(on: device)
                            if support != .none {
                                Text(device.title + (support == .planned ? " (planned)" : ""))
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Capsule().fill(Color.primary.opacity(0.08)))
                            }
                        }
                    }
                    divider
                    if apps.isEmpty {
                        note("No installed app uses this zone yet.")
                    } else {
                        ForEach(apps) { app in
                            HStack(spacing: 8) {
                                AppIconImage(name: app.icon).frame(width: 18).foregroundStyle(.secondary)
                                Text(app.name).font(.system(size: 13))
                            }
                        }
                    }
                    if zone == .island {
                        Button("Island settings…") { OrcSettings.open(.island) }.buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
        }
    }

    private var islandSection: some View {
        VStack(alignment: .leading, spacing: 22) {
            section("Island") {
                toggle("Show apps in the island at the top of the screen", isOn: Binding(
                    get: { store.settings.islandEnabled ?? true },
                    set: { store.setIslandEnabled($0) }
                ))
                note("Apps that declare the island zone show live status around the notch (or at the top centre on screens without one). Open the full view as set below, double-click it to open the app; the gear in the open island and right-click both reach these settings.")
            }
            section("Apps in the island") {
                let apps = IslandService.shared.islandCapableApps(in: store)
                if apps.isEmpty {
                    note("No app declares the island yet.")
                } else {
                    WrapLayout {
                        ForEach(apps, id: \.id) { app in
                            let shown = IslandService.shared.isShown(app.id, in: store)
                            choice((shown ? "✓ " : "") + app.name, selected: shown, help: shown ? "Click to take it out of the island" : "Click to show it in the island") {
                                store.setIslandApp(app.id, shown: !shown)
                            }
                        }
                    }
                    note("Apps taken out keep running; their status and island page stay out of the island. The gear in the open island has the same switches.")
                }
            }
            section("Open the full view") {
                WrapLayout {
                    let current = IslandService.shared.openMode(in: store)
                    ForEach(IslandOpenMode.allCases) { mode in
                        choice(mode.title, selected: current == mode, help: mode.help) { store.setIslandOpenMode(mode) }
                    }
                }
                if IslandService.shared.openMode(in: store) == .delayed {
                    let pause = store.settings.islandOpenDelay ?? IslandOpenMode.defaultPause
                    HStack(spacing: 10) {
                        Text("Pause").foregroundStyle(.secondary)
                        Slider(value: Binding(get: { pause }, set: { store.setIslandOpenDelay(($0 * 20).rounded() / 20) }), in: 0.1...2, step: 0.05)
                        Text(String(format: "%.2f s", pause)).frame(width: 60, alignment: .trailing).monospacedDigit()
                        Button("Reset") { store.setIslandOpenDelay(IslandOpenMode.defaultPause) }
                            .buttonStyle(SecondaryButtonStyle()).disabled(abs(pause - IslandOpenMode.defaultPause) < 0.001)
                    }
                    .font(.system(size: 13))
                }
                note(IslandService.shared.openMode(in: store) == .click
                     ? "Click mode: the island stays open when the pointer leaves, until you click outside it."
                     : "How the island opens to its full view. It closes the moment the pointer leaves it, unless it is pinned: the pin button in the open island keeps it open until you unpin it.")
            }
            section("Title in the closed island") {
                WrapLayout {
                    let current = IslandService.shared.titleMode(in: store)
                    ForEach(IslandTitleMode.allCases) { mode in
                        choice(mode.title, selected: current == mode, help: mode.help) { store.setIslandTitleMode(mode) }
                    }
                }
            }
            section("Position") {
                let current = store.settings.islandDisplay
                WrapLayout {
                    choice("Automatic", selected: current == nil, help: "The display with a notch, else the main display.") { store.setIslandDisplay(nil) }
                    choice("Main display", selected: current == "main", help: "The display with the menu bar.") { store.setIslandDisplay("main") }
                    ForEach(IslandGeometry.displayNames, id: \.self) { name in
                        choice(name, selected: current == name, help: "Show the island on this display.") { store.setIslandDisplay(name) }
                    }
                }
                if IslandService.shared.geometry.hasNotch {
                    note("The island sits on the notch of this display and cannot move sideways.")
                } else {
                    divider
                    let offset = store.settings.islandOffsetX ?? 0
                    HStack(spacing: 10) {
                        Text("Sideways").foregroundStyle(.secondary)
                        Slider(value: Binding(get: { offset }, set: { store.setIslandOffsetX($0.rounded()) }), in: -400...400, step: 10)
                        Text(offset == 0 ? "Centre" : "\(Int(offset)) pt").frame(width: 60, alignment: .trailing).monospacedDigit()
                        Button("Reset") { store.setIslandOffsetX(0) }.buttonStyle(SecondaryButtonStyle()).disabled(offset == 0)
                    }
                    .font(.system(size: 13))
                    note("This display has no notch, so the island is a pill at the top; move it sideways here.")
                }
            }
        }
    }

    private var appsSection: some View {
        section("Apps") {
            Text(store.runtimeMiniAppsPath).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            WrapLayout {
                Button("Open Apps Folder") { store.openRuntimeMiniAppsFolder() }.buttonStyle(PrimaryButtonStyle(compact: true))
                Button("Reload Apps") { store.reloadRuntimeMiniApps(announceInChat: false) }.buttonStyle(SecondaryButtonStyle())
            }
            ForEach(store.runtimeMiniAppIssues) { issue in
                divider
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(issue.folderName).font(.system(size: 13))
                        note(issue.message)
                    }
                    Spacer(minLength: 8)
                    Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([issue.folderURL]) }.buttonStyle(SecondaryButtonStyle())
                    Button("Move to Trash") { store.trashBrokenApp(issue) }.buttonStyle(SecondaryButtonStyle(destructive: true))
                }
            }
        }
    }

    private var trashSection: some View {
        section("Trash") {
            if trash.entries.isEmpty {
                note("Deleted apps appear here and are removed for good after \(AppTrash.retentionDays) days.")
            } else {
                ForEach(trash.entries) { entry in
                    HStack(spacing: 10) {
                        Image(systemName: entry.icon).frame(width: 22).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name).font(.system(size: 13))
                            note("\(ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file)) · \(trash.daysLeft(entry)) days left")
                        }
                        Spacer(minLength: 8)
                        Button("Restore") {
                            do {
                                try trash.restore(entry)
                                trashError = nil
                                store.reloadRuntimeMiniApps(announceInChat: false)
                            } catch { trashError = error.localizedDescription }
                        }
                        .buttonStyle(PrimaryButtonStyle(compact: true))
                        Button("Delete") { trash.delete(entry) }.buttonStyle(SecondaryButtonStyle(destructive: true))
                    }
                }
                divider
                HStack {
                    note("\(trash.entries.count) item\(trash.entries.count == 1 ? "" : "s") · \(ByteCountFormatter.string(fromByteCount: trash.totalBytes, countStyle: .file))")
                    Spacer()
                    Button("Empty Trash") { confirmEmpty = true }.buttonStyle(SecondaryButtonStyle(destructive: true))
                }
            }
            if let trashError { Text(trashError).font(.system(size: 12)).foregroundStyle(WorkspaceChrome.destructiveColor) }
        }
        .confirmationDialog("Permanently delete everything in the trash?", isPresented: $confirmEmpty) {
            Button("Empty Trash", role: .destructive) { trash.empty() }
        } message: { Text("This cannot be undone.") }
    }

    private var engine: WorkerKind {
        WorkerKind.chatEngine(chosen: store.settings.chatWorker) { $0.chatExecutable != nil }
    }

    private var models: [ChatModelOption] { engine.chatModels }

    private var defaultModel: String {
        WorkerKind.resolvedChatModel(store.settings.defaultChatModels?[engine.rawValue], in: models, default: engine.defaultChatModel)
    }

    private var effortLevels: [String] { models.first { $0.id == defaultModel }?.efforts ?? ["low", "medium", "high"] }

    private var defaultEffort: String {
        WorkerKind.resolvedChatEffort(store.settings.defaultChatEfforts?[engine.rawValue], levels: effortLevels)
    }

    private var signInText: String {
        switch status?.login {
        case .signedIn: "Signed in"
        case .signedOut: "Not signed in"
        case .unknown, nil: status == nil ? "Checking…" : "Unknown"
        }
    }

    private var status: ChatEngineStatus? { health.statuses[engine] }
}
