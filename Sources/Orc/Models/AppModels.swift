import Foundation

enum MiniAppSource: String, Codable, Equatable, Sendable {
    case builtIn
    case runtime
    case runtimeWeb

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        switch rawValue {
        case "builtIn":
            self = .builtIn
        case "runtimeWeb":
            self = .runtimeWeb
        case "runtime":
            self = .runtime
        default:
            self = .runtime
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var displayName: String {
        switch self {
        case .builtIn: "Built in"
        case .runtime: "Runtime"
        case .runtimeWeb: "Web Runtime"
        }
    }
}

enum RuntimeWebAppPermission: String, Codable, Equatable, CaseIterable, Sendable {
    case tasks
    case clipboard
    case clipboardRead
    case containerTools
    case storageRead
    case activeAppsRead
    case activeAppsControl
    case openURL
    case openApp
    case revealPath
    case terminal
    case workers
    case reloadApps
    /// Open and drive pages of the sites listed in the manifest's `webHosts` (see WebSurfaceService).
    case webSurface
    /// Show notifications with `window.orc.notify` (see AppNotices).
    case notifications
    /// Generate and edit images with `window.orc.ai.generateImage` (see ImageGenerationService).
    case imageGeneration
    /// Use the shared media library with `window.orc.media` (see MediaLibrary).
    case media
    /// With `media`: rename, retag and delete files other apps added (the Library app).
    case mediaManage
    /// The app's backend may read coding agents' session logs (`AppSandbox.agentSessionFolders`), read only.
    case agentSessionsRead
}

/// Where a web mini app can run. Orc on the Mac is always a target; the others
/// are reached over the delivery protocol described in docs/delivery.md.
enum DeliveryTarget: String, Codable, Equatable, CaseIterable, Sendable {
    case mac
    case web
    case ios
    case android
    case tv
    /// Planned: no Orc player for Windows yet. Kept in the model so apps can already declare it.
    case windows

    var isRemote: Bool { self != .mac }

    /// How a permission behaves on this target: run on the device itself,
    /// relayed to Orc on the paired Mac, or not offered at all.
    func availability(of permission: RuntimeWebAppPermission) -> DeliveryAvailability {
        guard isRemote else { return .native }
        switch permission {
        case .clipboard, .clipboardRead, .openURL:
            return .native
        case .tasks, .workers, .activeAppsRead, .storageRead, .containerTools, .reloadApps:
            return .relayed
        case .activeAppsControl, .openApp, .revealPath, .terminal, .webSurface, .notifications, .imageGeneration, .media, .mediaManage, .agentSessionsRead:
            return .unavailable
        }
    }

    /// Lenient decoding: unknown names are dropped and `mac` is always present,
    /// so a manifest written by a newer Orc still loads.
    static func normalized(_ names: [String]?) -> [DeliveryTarget] {
        let parsed = Set((names ?? []).compactMap(DeliveryTarget.init(rawValue:))).union([.mac])
        return allCases.filter(parsed.contains)
    }
}

enum DeliveryAvailability: String, Codable, Equatable, Sendable {
    case native
    case relayed
    case unavailable
}

extension RuntimeWebAppManifest {
    /// Permissions this app asks for that the given target cannot provide.
    func unavailablePermissions(on target: DeliveryTarget) -> [RuntimeWebAppPermission] {
        permissions.filter { target.availability(of: $0) == .unavailable }
    }
}

/// Optional local helper process for a web app. Orc starts it on demand,
/// gives it a loopback port in ORC_APP_PORT and asks the user before the first run.
struct RuntimeWebAppBackend: Codable, Equatable, Sendable {
    static let supportedRuntimes = ["node", "python3", "bun", "deno"]

    var runtime: String
    var entry: String
    var args: [String]
    var servesUI: Bool

    init(runtime: String, entry: String, args: [String] = [], servesUI: Bool = false) {
        self.runtime = runtime
        self.entry = entry
        self.args = args
        self.servesUI = servesUI
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        runtime = try container.decode(String.self, forKey: .runtime)
        entry = try container.decode(String.self, forKey: .entry)
        args = try container.decodeIfPresent([String].self, forKey: .args) ?? []
        servesUI = try container.decodeIfPresent(Bool.self, forKey: .servesUI) ?? false
    }
}

/// An action an app offers to the chat. The page registers the handler with `window.orc.tools.register(name, fn)`.
struct AppToolSpec: Codable, Equatable, Sendable {
    var name: String
    var description: String
    /// Plain-text description of the arguments, e.g. `{"query": "search text", "limit": "number, optional"}`.
    var parameters: String?
}

/// Know-how an app gives the chat: when and how to use the app's tools, its data and its conventions.
struct AppSkillSpec: Codable, Equatable, Sendable {
    var name: String
    var description: String
    var instructions: String
}

struct RuntimeWebAppManifest: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var id: String
    var kind: String
    var name: String
    var details: String
    var icon: String
    var projectPath: String
    var entry: String
    var permissions: [RuntimeWebAppPermission]
    var backend: RuntimeWebAppBackend?
    var targets: [DeliveryTarget]
    /// Schema 2: identity and distribution. All optional so version 1 manifests load unchanged.
    var version: String?
    var repo: String?
    var minOrcVersion: String?
    var install: [String]?
    var feedback: String?
    /// What the chat can do with this app (tools) and how (skills).
    var tools: [AppToolSpec]?
    var skills: [AppSkillSpec]?
    /// Sites a web surface may open, such as `music.youtube.com`. Subdomains are included.
    var webHosts: [String]?
    /// Zones the app uses on each device besides its main screen, such as the Mac island (see AppSurfaces.swift).
    var surfaces: [AppSurface]?
    /// Keyboard shortcuts the app lists in Orc's Keyboard Shortcuts window (see AppShortcuts.swift).
    var shortcuts: [AppShortcut]?
    /// Settings the app lists in Orc's Settings, one page per app (see AppSettingsSpec.swift).
    var settings: [AppSettingSpec]?
    /// Tests Orc runs after every change the chat makes (see AppTestSpec.swift).
    var tests: [AppTestSpec]?
    /// Outside accounts the app uses through Orc, such as Productive (see Connectors.swift).
    var connections: [AppConnectionSpec]?

    init(
        schemaVersion: Int = 1,
        id: String,
        kind: String = "runtimeWeb",
        name: String,
        details: String = "",
        icon: String = "globe",
        projectPath: String = "",
        entry: String = "index.html",
        permissions: [RuntimeWebAppPermission] = [],
        backend: RuntimeWebAppBackend? = nil,
        targets: [DeliveryTarget] = [.mac],
        version: String? = nil,
        repo: String? = nil,
        minOrcVersion: String? = nil,
        install: [String]? = nil,
        feedback: String? = nil,
        tools: [AppToolSpec]? = nil,
        skills: [AppSkillSpec]? = nil,
        webHosts: [String]? = nil,
        surfaces: [AppSurface]? = nil,
        shortcuts: [AppShortcut]? = nil,
        settings: [AppSettingSpec]? = nil,
        tests: [AppTestSpec]? = nil,
        connections: [AppConnectionSpec]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.kind = kind
        self.name = name
        self.details = details
        self.icon = icon
        self.projectPath = projectPath
        self.entry = entry
        self.permissions = permissions
        self.backend = backend
        self.targets = DeliveryTarget.normalized(targets.map(\.rawValue))
        self.version = version
        self.repo = repo
        self.minOrcVersion = minOrcVersion
        self.install = install
        self.feedback = feedback
        self.tools = tools
        self.skills = skills
        self.webHosts = webHosts
        self.surfaces = Self.normalizedSurfaces(surfaces)
        self.shortcuts = AppShortcut.normalized(shortcuts)
        self.settings = AppSettingSpec.normalized(settings)
        self.tests = AppTestSpec.normalized(tests)
        self.connections = connections?.isEmpty == false ? connections : nil
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case kind
        case name
        case details
        case icon
        case projectPath
        case entry
        case permissions
        case backend
        case targets
        case version
        case repo
        case minOrcVersion
        case install
        case feedback
        case tools
        case skills
        case webHosts
        case surfaces
        case shortcuts
        case settings
        case tests
        case connections
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        version = try container.decodeIfPresent(String.self, forKey: .version)
        repo = try container.decodeIfPresent(String.self, forKey: .repo)
        minOrcVersion = try container.decodeIfPresent(String.self, forKey: .minOrcVersion)
        install = try container.decodeIfPresent([String].self, forKey: .install)
        feedback = try container.decodeIfPresent(String.self, forKey: .feedback)
        tools = try container.decodeIfPresent([AppToolSpec].self, forKey: .tools)
        skills = try container.decodeIfPresent([AppSkillSpec].self, forKey: .skills)
        webHosts = try container.decodeIfPresent([String].self, forKey: .webHosts)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "runtimeWeb"
        name = try container.decode(String.self, forKey: .name)
        details = try container.decodeIfPresent(String.self, forKey: .details) ?? ""
        icon = try container.decodeIfPresent(String.self, forKey: .icon) ?? "globe"
        projectPath = try container.decodeIfPresent(String.self, forKey: .projectPath) ?? ""
        entry = try container.decodeIfPresent(String.self, forKey: .entry) ?? "index.html"
        permissions = try container.decodeIfPresent([RuntimeWebAppPermission].self, forKey: .permissions) ?? []
        backend = try container.decodeIfPresent(RuntimeWebAppBackend.self, forKey: .backend)
        targets = DeliveryTarget.normalized(try container.decodeIfPresent([String].self, forKey: .targets))
        surfaces = Self.normalizedSurfaces(try? container.decodeIfPresent([AppSurface].self, forKey: .surfaces))
        shortcuts = AppShortcut.normalized(try? container.decodeIfPresent([AppShortcut].self, forKey: .shortcuts))
        settings = AppSettingSpec.normalized(try? container.decodeIfPresent([AppSettingSpec].self, forKey: .settings))
        tests = AppTestSpec.normalized(try? container.decodeIfPresent([AppTestSpec].self, forKey: .tests))
        connections = AppConnectionSpec.normalized(try? container.decodeIfPresent([AppConnectionSpec.LenientConnection].self, forKey: .connections))
    }
}

/// `major.minor.patch`, compared numerically. Used for mini app versions and `minOrcVersion`.
struct SemanticVersion: Comparable, Equatable, Sendable {
    let parts: [Int]

    init?(_ text: String) {
        let trimmed = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let core = trimmed.split(separator: "-", maxSplits: 1).first.map(String.init) ?? trimmed
        let numbers = core.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...3).contains(numbers.count), !numbers.contains(where: { $0 == nil }) else { return nil }
        parts = numbers.compactMap { $0 } + Array(repeating: 0, count: 3 - numbers.count)
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
}

struct RuntimeMiniAppLoadIssue: Identifiable, Equatable, Sendable {
    let id = UUID()
    /// Name of the app folder under Apps/ that failed to load.
    var folderName: String
    var message: String
    var folderURL: URL
}

enum WorkerKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case codex
    case claude
    /// Google's Antigravity CLI (`agy`), which replaced Gemini CLI for personal Google accounts.
    case antigravity

    var id: String { rawValue }

    /// Saved state from builds that still offered Gemini loads as Codex instead of failing to decode.
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        self = WorkerKind(rawValue: value) ?? .codex
    }

    var displayName: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        case .antigravity: "Antigravity"
        }
    }

    var providerName: String {
        switch self {
        case .codex: "OpenAI"
        case .claude: "Anthropic"
        case .antigravity: "Google"
        }
    }

    var chatModelOptions: [String] {
        switch self {
        case .codex:
            ["gpt-5.4-mini", "gpt-5.5", "gpt-5.4"]
        case .claude:
            ["claude-haiku-4-5", "claude-sonnet-4-6", "claude-opus-4-7"]
        case .antigravity:
            WorkerKind.antigravityFallbackModels.map(\.id)
        }
    }

    var taskModelOptions: [String] {
        switch self {
        case .codex:
            ["gpt-5.5", "gpt-5.4", "gpt-5.4-mini"]
        case .claude:
            ["claude-opus-4-7", "claude-sonnet-4-6", "claude-haiku-4-5"]
        case .antigravity:
            WorkerKind.antigravityFallbackModels.map(\.id)
        }
    }
}

enum CodexSandboxMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case workspaceWrite = "workspace-write"
    case dangerFullAccess = "danger-full-access"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .workspaceWrite: "Workspace Write"
        case .dangerFullAccess: "Danger Full Access"
        }
    }

    var cliValue: String { rawValue }
}

enum TaskStatus: String, CaseIterable, Codable, Identifiable, Sendable {
    case queued
    case running
    case blocked
    case review
    case completed
    case failed
    case cancelled

    var id: String { rawValue }

    var displayName: String {
        rawValue.capitalized
    }

    var systemImage: String {
        switch self {
        case .queued: "tray"
        case .running: "bolt.fill"
        case .blocked: "questionmark.circle.fill"
        case .review: "checkmark.seal.fill"
        case .completed: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .cancelled: "minus.circle.fill"
        }
    }
}

struct PMTask: Identifiable, Codable, Equatable {
    var id: UUID
    var title: String
    var prompt: String
    var projectPath: String
    var worker: WorkerKind
    var model: String
    var provider: String
    var status: TaskStatus
    var createdAt: Date
    var updatedAt: Date
    var output: String
    var questions: [String]
    var resultSummary: String
    var errorMessage: String?
    var processID: Int32?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case prompt
        case projectPath
        case worker
        case model
        case provider
        case status
        case createdAt
        case updatedAt
        case output
        case questions
        case resultSummary
        case errorMessage
        case processID
    }

    init(
        id: UUID = UUID(),
        title: String,
        prompt: String,
        projectPath: String,
        worker: WorkerKind,
        model: String = "",
        provider: String = "",
        status: TaskStatus = .queued,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        output: String = "",
        questions: [String] = [],
        resultSummary: String = "",
        errorMessage: String? = nil,
        processID: Int32? = nil
    ) {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.projectPath = projectPath
        self.worker = worker
        self.model = model
        self.provider = provider
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.output = output
        self.questions = questions
        self.resultSummary = resultSummary
        self.errorMessage = errorMessage
        self.processID = processID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        prompt = try container.decode(String.self, forKey: .prompt)
        projectPath = try container.decode(String.self, forKey: .projectPath)
        worker = try container.decode(WorkerKind.self, forKey: .worker)
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
        provider = try container.decodeIfPresent(String.self, forKey: .provider) ?? ""
        status = try container.decode(TaskStatus.self, forKey: .status)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        output = try container.decode(String.self, forKey: .output)
        questions = try container.decode([String].self, forKey: .questions)
        resultSummary = try container.decode(String.self, forKey: .resultSummary)
        errorMessage = try container.decodeIfPresent(String.self, forKey: .errorMessage)
        processID = try container.decodeIfPresent(Int32.self, forKey: .processID)
    }
}

enum ChatRole: String, Codable, Sendable {
    case user
    case assistant
    case worker
    case system

    var displayName: String {
        switch self {
        case .user: "User"
        case .assistant: "Orc"
        case .worker: "Worker"
        case .system: "System"
        }
    }
}

struct MiniAppDefinition: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var kind: String
    var name: String
    var details: String
    var source: MiniAppSource
    var icon: String
    var promptTemplate: String
    var worker: WorkerKind
    var model: String
    var provider: String
    var projectPath: String
    var runtimeID: String?
    var runtimeWebManifest: RuntimeWebAppManifest?
    var runtimeFolderPath: String?
    var runtimeVersionToken: String?

    init(
        id: UUID = UUID(),
        kind: String = "prompt",
        name: String,
        details: String = "",
        source: MiniAppSource = .runtime,
        icon: String = "",
        promptTemplate: String = "",
        worker: WorkerKind = .codex,
        model: String = "",
        provider: String = "",
        projectPath: String = "",
        runtimeID: String? = nil,
        runtimeWebManifest: RuntimeWebAppManifest? = nil,
        runtimeFolderPath: String? = nil,
        runtimeVersionToken: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.details = details
        self.source = source
        self.icon = icon
        self.promptTemplate = promptTemplate
        self.worker = worker
        self.model = model
        self.provider = provider
        self.projectPath = projectPath
        self.runtimeID = runtimeID
        self.runtimeWebManifest = runtimeWebManifest
        self.runtimeFolderPath = runtimeFolderPath
        self.runtimeVersionToken = runtimeVersionToken
    }

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case name
        case details
        case source
        case icon
        case promptTemplate
        case worker
        case model
        case provider
        case projectPath
        case runtimeID
        case runtimeWebManifest
        case runtimeFolderPath
        case runtimeVersionToken
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "prompt"
        name = try container.decode(String.self, forKey: .name)
        details = try container.decode(String.self, forKey: .details)
        source = try container.decodeIfPresent(MiniAppSource.self, forKey: .source) ?? .runtime
        icon = try container.decodeIfPresent(String.self, forKey: .icon) ?? ""
        promptTemplate = try container.decode(String.self, forKey: .promptTemplate)
        worker = try container.decode(WorkerKind.self, forKey: .worker)
        model = try container.decode(String.self, forKey: .model)
        provider = try container.decode(String.self, forKey: .provider)
        projectPath = try container.decode(String.self, forKey: .projectPath)
        runtimeID = try container.decodeIfPresent(String.self, forKey: .runtimeID)
        runtimeWebManifest = try container.decodeIfPresent(RuntimeWebAppManifest.self, forKey: .runtimeWebManifest)
        runtimeFolderPath = try container.decodeIfPresent(String.self, forKey: .runtimeFolderPath)
        runtimeVersionToken = try container.decodeIfPresent(String.self, forKey: .runtimeVersionToken)
    }
}

struct ChatMessage: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var role: ChatRole
    var text: String
    var createdAt: Date
    var taskID: UUID?

    init(
        id: UUID = UUID(),
        role: ChatRole,
        text: String,
        createdAt: Date = Date(),
        taskID: UUID? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.taskID = taskID
    }
}

enum ComposerMentionKind: String, Identifiable {
    case app
    case task

    var id: String { rawValue }
}

struct ComposerMentionSuggestion: Identifiable, Equatable, Sendable {
    var id: String { token }
    var kind: ComposerMentionKind
    var token: String
    var title: String
    var subtitle: String
    var systemImage: String
}

struct TaskMemoryEntry: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var taskID: UUID
    var title: String
    var prompt: String
    var resultSummary: String
    var status: TaskStatus
    var worker: WorkerKind
    var model: String
    var provider: String
    var projectPath: String
    var createdAt: Date
    var updatedAt: Date

    init(task: PMTask) {
        id = UUID()
        taskID = task.id
        title = task.title
        prompt = task.prompt
        resultSummary = task.resultSummary
        status = task.status
        worker = task.worker
        model = task.model
        provider = task.provider
        projectPath = task.projectPath
        createdAt = Date()
        updatedAt = Date()
    }
}

struct AppSettings: Codable, Equatable, Sendable {
    var codexPath: String
    var codexSandboxMode: CodexSandboxMode?
    var claudePath: String
    var antigravityPath: String?
    var preferredWorker: WorkerKind
    var chatWorker: WorkerKind?
    var taskWorker: WorkerKind?
    var projectPaths: [String]
    var selectedProjectPath: String?
    var maxConcurrentWorkers: Int
    var notificationsEnabled: Bool
    var hotKeyEnabled: Bool
    var appendToLatestTaskByDefault: Bool?
    var codexModel: String?
    var codexProvider: String?
    var claudeModel: String?
    var chatModel: String?
    var chatProvider: String?
    var taskModel: String?
    var taskProvider: String?
    var miniApps: [MiniAppDefinition]?
    /// Nil means on: an empty commit message is written by the Chat engine.
    var aiCommitMessages: Bool?
    var designGuideEnabled: Bool?
    /// `DesignSystem.id` the agent builds apps in; nil means none (the built-in guide decides).
    var designSystemID: String?
    /// `AgentSkill.id`s given to the agent; nil means all of them.
    var agentSkillIDs: [String]?
    /// The model and reasoning effort a chat starts with, per engine (keyed by `WorkerKind.rawValue`). Nil means the engine's own default.
    /// Nil means off: Chat may only propose shell commands when this is on, and each one still needs approval.
    var chatShellEnabled: Bool?
    /// Nil means on: apps that declare the island surface show in the notch area at the top of the screen.
    var islandEnabled: Bool?
    /// Ids of apps that declare the island but are kept out of it. Nil or empty shows every island app.
    var islandHiddenApps: [String]?
    /// Ids of island apps whose waiting items stay in the Waiting list without opening the island by themselves.
    var islandQuietApps: [String]?
    /// Seconds a process that starts (or starts waiting) is announced in a larger island before it settles. Nil means 3;
    /// 0 turns announcing off.
    var islandAnnounceSeconds: Double?
    /// Nil or false: a paused process (`playing: false`) leaves the island until it runs again. True keeps it.
    var islandKeepPausedMedia: Bool?
    /// Nil or true: the process last opened in the island takes the closed island. False: it keeps what it shows.
    var islandMiniFollowsOpened: Bool?
    /// Whose notch is drawn when several notch apps run (NotchApps, Orc, NotchNook...): the app's lowercased name, nil until
    /// chosen. NotchApps and Orc send the choice to each other (`RivalNotchApps`); `islandNotchOwnerAt` says which is newer.
    var islandNotchOwner: String?
    var islandNotchOwnerAt: Double?
    /// Programs outside Orc that asked to show in the island (`orc-island`, agent hooks), with the user's answer.
    var islandSources: [IslandSource]?
    /// `IslandHUD.Kind` raw values the island does not show (volume, brightness, keyboard, battery). Nil shows all.
    var islandHUDOff: [String]?
    /// Ids of island apps the user added with + to show all the time (the app hears it as `tracked`, for example Memory &
    /// CPU then shows its status even while its tab is closed).
    var islandTrackedApps: [String]?
    /// Seconds the island stays after the pointer leaves it. Nil means 0.4.
    var islandCloseDelay: Double?
    /// Nil or false: while the island is on, Orc's notifications show there and not as macOS banners. True: both.
    var islandNotificationsAlsoMacOS: Bool?
    /// `IslandSystemNoticeMode` raw value: how other apps' macOS notifications show while the island is on. Nil means `island`.
    var islandSystemNotices: String?
    /// `IslandTitleMode` raw value: what the closed island shows of an app's title. Nil means `short`.
    var islandTitleMode: String?
    /// `IslandOpenMode` raw value: what opens the full island view. Nil means `delayed`. Closing is always on leaving.
    var islandOpenMode: String?
    /// Seconds the pointer must rest on the island before "Hover, after a pause" opens it. Nil is `IslandOpenMode.defaultPause`.
    var islandOpenDelay: Double?
    /// Which display carries the island: nil picks the one with a notch, else the main one; "main" the main display;
    /// anything else the display with that name.
    var islandDisplay: String?
    /// Sideways shift in points of the island pill on a display without a notch (the notch itself cannot move). Nil is 0.
    var islandOffsetX: Double?
    /// Nil means on: Orc tests an app after each change the chat makes and sends failures back to fix.
    var appTestsEnabled: Bool?
    /// Fix rounds the chat gets per request when tests fail. Nil is `AppTestReport.maxFixRounds`.
    var appTestFixRounds: Int?
    /// What the user set for each app's declared settings, by the app's runtime id, then the setting id.
    var appSettingValues: [String: [String: AppSettingValue]]?
    var defaultChatModels: [String: String]?
    var defaultChatEfforts: [String: String]?

    static var defaultCodexPath: String { CLILocator.find("codex") ?? "codex" }
    static var defaultClaudePath: String { CLILocator.find("claude") ?? "claude" }

    /// A saved path that no longer exists (another machine, a removed Node version) falls back to what is installed here.
    static func resolvedExecutable(_ saved: String?, fallback: String) -> String {
        if let saved, !saved.isEmpty, FileManager.default.isExecutableFile(atPath: saved) { return saved }
        return fallback
    }
    static let defaultCodexModel = "gpt-6.1-sol"
    static let defaultClaudeModel = "claude-sonnet-4-6"
    static let defaultChatModel = defaultCodexModel
    static let defaultTaskModel = defaultCodexModel

    static let defaults = AppSettings(
        codexPath: defaultCodexPath,
        codexSandboxMode: .workspaceWrite,
        claudePath: defaultClaudePath,
        preferredWorker: .codex,
        chatWorker: nil,
        taskWorker: .codex,
        projectPaths: [],
        selectedProjectPath: nil,
        maxConcurrentWorkers: 3,
        notificationsEnabled: true,
        hotKeyEnabled: true,
        appendToLatestTaskByDefault: false,
        codexModel: defaultCodexModel,
        codexProvider: "OpenAI",
        claudeModel: defaultClaudeModel,
        chatModel: defaultChatModel,
        chatProvider: "OpenAI",
        taskModel: defaultTaskModel,
        taskProvider: "OpenAI",
        miniApps: [],
        aiCommitMessages: true,
        designGuideEnabled: true
    )

    var normalized: AppSettings {
        var copy = self
        copy.maxConcurrentWorkers = min(max(copy.maxConcurrentWorkers, 1), 3)
        copy.codexSandboxMode = copy.codexSandboxMode ?? .workspaceWrite
        copy.codexPath = Self.resolvedExecutable(copy.codexPath, fallback: Self.defaultCodexPath)
        copy.claudePath = Self.resolvedExecutable(copy.claudePath, fallback: Self.defaultClaudePath)
        copy.taskWorker = copy.taskWorker ?? copy.preferredWorker
        copy.preferredWorker = copy.taskWorker ?? copy.preferredWorker
        copy.appendToLatestTaskByDefault = copy.appendToLatestTaskByDefault ?? false
        copy.codexModel = Self.normalizedCodexModel(copy.codexModel)
        copy.codexProvider = Self.normalizedCodexProvider(copy.codexProvider)
        copy.claudeModel = Self.normalizedClaudeModel(copy.claudeModel)
        let normalizedChatWorker = copy.chatWorker ?? .codex
        let normalizedTaskWorker = copy.taskWorker ?? .codex
        copy.chatProvider = normalizedChatWorker.providerName
        copy.taskProvider = normalizedTaskWorker.providerName
        copy.chatModel = Self.normalizedModel(copy.chatModel, for: normalizedChatWorker, purpose: .chat)
        copy.taskModel = Self.normalizedModel(copy.taskModel, for: normalizedTaskWorker, purpose: .task)
        var miniApps = (copy.miniApps ?? [])
        miniApps.removeAll { $0.kind != "chat" }
        if !miniApps.contains(where: { $0.kind == "chat" }) {
            miniApps.insert(MiniAppDefinition(
                id: UUID(uuidString: "41D73278-E4C2-4690-901F-A96642DAE531")!,
                kind: "chat", name: "Chat", details: "A space to ask, think, and explore.",
                source: .builtIn, icon: "bubble.left.and.bubble.right.fill"
            ), at: 0)
        }
        copy.miniApps = miniApps
        return copy
    }

    private static func normalizedCodexModel(_ model: String?) -> String {
        let value = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !value.isEmpty, !value.lowercased().hasPrefix("gemini-") else {
            return defaultCodexModel
        }
        return value
    }

    private static func normalizedCodexProvider(_ provider: String?) -> String {
        let value = provider?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !value.isEmpty, value.lowercased() != "google" else {
            return "OpenAI"
        }
        return value
    }

    private static func normalizedClaudeModel(_ model: String?) -> String {
        let value = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value.isEmpty || value == "claude-sonnet-4" {
            return defaultClaudeModel
        }
        return value
    }

    private static func normalizedOptionalTaskModel(_ model: String?) -> String {
        let value = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value == "gemini-3.5-pro" || value == "gemini-3-pro-preview" {
            return ""
        }
        return value
    }

    private enum ModelPurpose {
        case chat
        case task
    }

    private static func normalizedModel(_ model: String?, for worker: WorkerKind, purpose: ModelPurpose) -> String {
        let trimmed = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch worker {
        case .codex:
            return normalizedCodexModel(trimmed)
        case .claude:
            return normalizedClaudeModel(trimmed)
        case .antigravity:
            return trimmed.isEmpty ? WorkerKind.antigravity.defaultChatModel : trimmed
        }
    }
}

struct PersistedState: Codable {
    var schemaVersion: Int?
    var tasks: [PMTask]
    var messages: [ChatMessage]
    var settings: AppSettings
    var orchestratorMemory: [TaskMemoryEntry]?
}
