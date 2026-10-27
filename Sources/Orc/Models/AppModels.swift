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
}

/// Where a web mini app can run. Orc on the Mac is always a target; the others
/// are reached over the delivery protocol described in docs/delivery.md.
enum DeliveryTarget: String, Codable, Equatable, CaseIterable, Sendable {
    case mac
    case web
    case ios
    case android
    case tv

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
        case .activeAppsControl, .openApp, .revealPath, .terminal:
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
        feedback: String? = nil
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
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        version = try container.decodeIfPresent(String.self, forKey: .version)
        repo = try container.decodeIfPresent(String.self, forKey: .repo)
        minOrcVersion = try container.decodeIfPresent(String.self, forKey: .minOrcVersion)
        install = try container.decodeIfPresent([String].self, forKey: .install)
        feedback = try container.decodeIfPresent(String.self, forKey: .feedback)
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

enum RuntimeMiniAppBlockType: String, Codable, Equatable, CaseIterable, Sendable {
    case stack
    case group
    case divider
    case text
    case input
    case textarea
    case button
}

enum RuntimeMiniAppAxis: String, Codable, Equatable, CaseIterable, Sendable {
    case vertical
    case horizontal
}

enum RuntimeMiniAppActionType: String, Codable, Equatable, CaseIterable, Sendable {
    case submitTask
    case copyToClipboard
    case openURL
    case openApp
    case revealPath
}

struct RuntimeMiniAppAction: Codable, Equatable, Sendable {
    var type: RuntimeMiniAppActionType
    var template: String

    init(type: RuntimeMiniAppActionType, template: String = "") {
        self.type = type
        self.template = template
    }
}

struct RuntimeMiniAppBlock: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var type: RuntimeMiniAppBlockType
    var layout: RuntimeMiniAppAxis
    var title: String
    var text: String
    var placeholder: String
    var key: String
    var action: RuntimeMiniAppAction?
    var blocks: [RuntimeMiniAppBlock]

    init(
        id: String,
        type: RuntimeMiniAppBlockType,
        layout: RuntimeMiniAppAxis = .vertical,
        title: String = "",
        text: String = "",
        placeholder: String = "",
        key: String = "",
        action: RuntimeMiniAppAction? = nil,
        blocks: [RuntimeMiniAppBlock] = []
    ) {
        self.id = id
        self.type = type
        self.layout = layout
        self.title = title
        self.text = text
        self.placeholder = placeholder
        self.key = key
        self.action = action
        self.blocks = blocks
    }

    enum CodingKeys: String, CodingKey {
        case id
        case type
        case layout
        case title
        case text
        case placeholder
        case key
        case action
        case blocks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        type = try container.decode(RuntimeMiniAppBlockType.self, forKey: .type)
        layout = try container.decodeIfPresent(RuntimeMiniAppAxis.self, forKey: .layout) ?? .vertical
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        placeholder = try container.decodeIfPresent(String.self, forKey: .placeholder) ?? ""
        key = try container.decodeIfPresent(String.self, forKey: .key) ?? ""
        action = try container.decodeIfPresent(RuntimeMiniAppAction.self, forKey: .action)
        blocks = try container.decodeIfPresent([RuntimeMiniAppBlock].self, forKey: .blocks) ?? []
    }
}

struct RuntimeMiniAppManifest: Codable, Equatable, Sendable {
    var schemaVersion: Int
    var id: String
    var kind: String
    var name: String
    var details: String
    var icon: String
    var projectPath: String
    var worker: WorkerKind?
    var model: String?
    var provider: String?
    var blocks: [RuntimeMiniAppBlock]

    init(
        schemaVersion: Int = 1,
        id: String,
        kind: String = "runtime",
        name: String,
        details: String = "",
        icon: String = "sparkles",
        projectPath: String = "",
        worker: WorkerKind? = nil,
        model: String? = nil,
        provider: String? = nil,
        blocks: [RuntimeMiniAppBlock]
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.kind = kind
        self.name = name
        self.details = details
        self.icon = icon
        self.projectPath = projectPath
        self.worker = worker
        self.model = model
        self.provider = provider
        self.blocks = blocks
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case kind
        case name
        case details
        case icon
        case projectPath
        case worker
        case model
        case provider
        case blocks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "runtime"
        name = try container.decode(String.self, forKey: .name)
        details = try container.decodeIfPresent(String.self, forKey: .details) ?? ""
        icon = try container.decodeIfPresent(String.self, forKey: .icon) ?? "sparkles"
        projectPath = try container.decodeIfPresent(String.self, forKey: .projectPath) ?? ""
        worker = try container.decodeIfPresent(WorkerKind.self, forKey: .worker)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        provider = try container.decodeIfPresent(String.self, forKey: .provider)
        blocks = try container.decodeIfPresent([RuntimeMiniAppBlock].self, forKey: .blocks) ?? []
    }
}

struct RuntimeMiniAppLoadIssue: Identifiable, Equatable, Sendable {
    let id = UUID()
    var fileName: String
    var message: String
}

enum WorkerKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case codex
    case claude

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
        }
    }

    var providerName: String {
        switch self {
        case .codex: "OpenAI"
        case .claude: "Anthropic"
        }
    }

    var chatModelOptions: [String] {
        switch self {
        case .codex:
            ["gpt-5.4-mini", "gpt-5.5", "gpt-5.4"]
        case .claude:
            ["claude-haiku-4-5", "claude-sonnet-4-6", "claude-opus-4-7"]
        }
    }

    var taskModelOptions: [String] {
        switch self {
        case .codex:
            ["gpt-5.5", "gpt-5.4", "gpt-5.4-mini"]
        case .claude:
            ["claude-opus-4-7", "claude-sonnet-4-6", "claude-haiku-4-5"]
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
    var runtimeManifest: RuntimeMiniAppManifest?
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
        runtimeManifest: RuntimeMiniAppManifest? = nil,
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
        self.runtimeManifest = runtimeManifest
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
        case runtimeManifest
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
        runtimeManifest = try container.decodeIfPresent(RuntimeMiniAppManifest.self, forKey: .runtimeManifest)
        runtimeWebManifest = try container.decodeIfPresent(RuntimeWebAppManifest.self, forKey: .runtimeWebManifest)
        runtimeFolderPath = try container.decodeIfPresent(String.self, forKey: .runtimeFolderPath)
        runtimeVersionToken = try container.decodeIfPresent(String.self, forKey: .runtimeVersionToken)
    }

    static let clipboardHistory = MiniAppDefinition(
        id: UUID(uuidString: "4F8F9B6A-7B4F-4D5D-9A54-0A07F54C8B34")!,
        kind: "clipboardHistory",
        name: "Clipboard History",
        details: "Recent text copied on this Mac.",
        source: .builtIn,
        icon: "doc.on.clipboard",
        promptTemplate: "",
        worker: .codex
    )

    static let devices = MiniAppDefinition(
        id: UUID(uuidString: "C3D1E0A2-5B7F-4E8C-9F21-6A4D2B8E7C10")!,
        kind: "devices",
        name: "Devices",
        details: "Open your apps on phones and browsers on the same Wi-Fi.",
        source: .builtIn,
        icon: "iphone.and.arrow.forward",
        promptTemplate: "",
        worker: .codex
    )

    static let activeApps = MiniAppDefinition(
        id: UUID(uuidString: "9D037695-5537-49F9-96D9-351F7D3F17E9")!,
        kind: "activeApps",
        name: "Active Apps",
        details: "Sleep and resume running Mac apps.",
        source: .builtIn,
        icon: "macwindow.badge.plus",
        promptTemplate: "",
        worker: .codex
    )

    static let musicPlayer = MiniAppDefinition(
        id: UUID(uuidString: "2A0F70B8-53CB-4C20-A1B6-7990897E89C8")!,
        kind: "musicPlayer",
        name: "Music",
        details: "Local songs player.",
        source: .builtIn,
        icon: "music.note",
        promptTemplate: "",
        worker: .codex
    )

    static let imageMinifier = MiniAppDefinition(
        id: UUID(uuidString: "69B86AF2-8C06-4D0E-A359-1C7E9A2FB3C2")!,
        kind: "imageMinifier",
        name: "Image Minifier",
        details: "Compress and resize image files.",
        source: .builtIn,
        icon: "photo",
        promptTemplate: "",
        worker: .codex
    )

    static let socialDownloader = MiniAppDefinition(
        id: UUID(uuidString: "96B4BB7A-2E0B-4A5C-9E7F-E96DEB487DAA")!,
        kind: "socialDownloader",
        name: "Video Downloader",
        details: "Download YouTube or Instagram videos with yt-dlp.",
        source: .builtIn,
        icon: "arrow.down.circle",
        promptTemplate: "",
        worker: .codex
    )
}

struct ClipboardHistoryItem: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var text: String
    var copiedAt: Date

    init(id: UUID = UUID(), text: String, copiedAt: Date = Date()) {
        self.id = id
        self.text = text
        self.copiedAt = copiedAt
    }
}

struct MusicTrack: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var title: String
    var artist: String
    var filePath: String
    var sourceURL: String?
    var sourceKind: String?
    var addedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case artist
        case filePath
        case sourceURL
        case sourceKind
        case addedAt
    }

    init(
        id: UUID = UUID(),
        title: String,
        artist: String = "",
        filePath: String = "",
        sourceURL: String? = nil,
        sourceKind: String? = nil,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.filePath = filePath
        self.sourceURL = sourceURL
        self.sourceKind = sourceKind
        self.addedAt = addedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        artist = try container.decodeIfPresent(String.self, forKey: .artist) ?? ""
        filePath = try container.decodeIfPresent(String.self, forKey: .filePath) ?? ""
        sourceURL = try container.decodeIfPresent(String.self, forKey: .sourceURL)
        sourceKind = try container.decodeIfPresent(String.self, forKey: .sourceKind)
        addedAt = try container.decode(Date.self, forKey: .addedAt)
    }
}

struct MusicSourceRecord: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var title: String
    var artist: String
    var url: String
    var kind: String
    var addedAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        artist: String = "",
        url: String,
        kind: String = "youtubeMusic",
        addedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.url = url
        self.kind = kind
        self.addedAt = addedAt
    }
}

enum MusicServiceKind: String, CaseIterable, Identifiable, Sendable {
    case spotify
    case appleMusic
    case youtubeMusic

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .spotify: "Spotify"
        case .appleMusic: "Apple Music"
        case .youtubeMusic: "YouTube Music"
        }
    }

    var systemImage: String {
        switch self {
        case .spotify: "dot.radiowaves.left.and.right"
        case .appleMusic: "music.note"
        case .youtubeMusic: "play.rectangle"
        }
    }
}

enum YouTubeCookiesBrowser: String, CaseIterable, Identifiable, Sendable {
    case none
    case safari
    case chrome
    case brave
    case firefox
    case edge

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: "No Cookies"
        case .safari: "Safari"
        case .chrome: "Chrome"
        case .brave: "Brave"
        case .firefox: "Firefox"
        case .edge: "Edge"
        }
    }

    var ytDLPValue: String? {
        switch self {
        case .none: nil
        case .safari: "safari"
        case .chrome: "chrome"
        case .brave: "brave"
        case .firefox: "firefox"
        case .edge: "edge"
        }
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
        chatWorker: .codex,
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
        miniApps: []
    )

    var normalized: AppSettings {
        var copy = self
        copy.maxConcurrentWorkers = min(max(copy.maxConcurrentWorkers, 1), 3)
        copy.codexSandboxMode = copy.codexSandboxMode ?? .workspaceWrite
        copy.codexPath = Self.resolvedExecutable(copy.codexPath, fallback: Self.defaultCodexPath)
        copy.claudePath = Self.resolvedExecutable(copy.claudePath, fallback: Self.defaultClaudePath)
        copy.chatWorker = copy.chatWorker ?? .codex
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
        var miniApps = (copy.miniApps ?? []).map(Self.normalizedMiniApp)
        miniApps.removeAll { $0.kind == "webApp" }
        if !miniApps.contains(where: { $0.kind == "clipboardHistory" }) {
            miniApps.insert(.clipboardHistory, at: 0)
        }
        if !miniApps.contains(where: { $0.kind == "activeApps" }) {
            let insertionIndex = min(1, miniApps.count)
            miniApps.insert(.activeApps, at: insertionIndex)
        }
        if !miniApps.contains(where: { $0.kind == "musicPlayer" }) {
            miniApps.append(.musicPlayer)
        }
        if !miniApps.contains(where: { $0.kind == "imageMinifier" }) {
            miniApps.append(.imageMinifier)
        }
        if !miniApps.contains(where: { $0.kind == "socialDownloader" }) {
            miniApps.append(.socialDownloader)
        }
        if !miniApps.contains(where: { $0.kind == "devices" }) {
            miniApps.append(.devices)
        }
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

    private static func normalizedMiniApp(_ miniApp: MiniAppDefinition) -> MiniAppDefinition {
        var copy = miniApp
        switch copy.kind {
        case "clipboardHistory":
            copy.source = .builtIn
            if copy.icon.isEmpty { copy.icon = "doc.on.clipboard" }
        case "activeApps":
            copy.source = .builtIn
            if copy.icon.isEmpty { copy.icon = "macwindow.badge.plus" }
        case "musicPlayer":
            copy.source = .builtIn
            if copy.icon.isEmpty { copy.icon = "music.note" }
        case "imageMinifier":
            copy.source = .builtIn
            if copy.icon.isEmpty { copy.icon = "photo" }
        case "socialDownloader":
            copy.source = .builtIn
            if copy.icon.isEmpty { copy.icon = "arrow.down.circle" }
        case "devices":
            copy.source = .builtIn
            if copy.icon.isEmpty { copy.icon = "iphone.and.arrow.forward" }
        default:
            copy.source = .runtime
        }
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
        }
    }
}

struct PersistedState: Codable {
    var schemaVersion: Int?
    var tasks: [PMTask]
    var messages: [ChatMessage]
    var settings: AppSettings
    var clipboardHistory: [ClipboardHistoryItem]?
    var musicTracks: [MusicTrack]?
    var orchestratorMemory: [TaskMemoryEntry]?
}
