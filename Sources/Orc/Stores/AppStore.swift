import AppKit
import AVFoundation
import CryptoKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class AppStore: ObservableObject {
    static let shared = AppStore()
    @Published var requestedMiniAppID: UUID?
    @Published private(set) var miniAppPresentations: [UUID: MiniAppDefinition] = [:]
    @Published private(set) var deletedMiniAppIDs: Set<UUID> = Set(
        (UserDefaults.standard.stringArray(forKey: "OrcDeletedMiniApps") ?? []).compactMap(UUID.init(uuidString:))
    )

    @Published private(set) var tasks: [PMTask] = []
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var clipboardHistory: [ClipboardHistoryItem] = []
    @Published private(set) var activeApps: [ActiveAppSnapshot] = []
    @Published private(set) var activeAppsStatus: String?
    @Published private(set) var musicTracks: [MusicTrack] = []
    @Published private(set) var orchestratorMemory: [TaskMemoryEntry] = []
    @Published private(set) var currentMusicTrackID: UUID?
    @Published private(set) var isMusicPlaying = false
    @Published private(set) var isMusicDownloading = false
    @Published private(set) var musicDownloadStatus: String?
    @Published private(set) var imageMinifierStatus: String?
    @Published private(set) var isVideoDownloading = false
    @Published private(set) var videoDownloadStatus: String?
    @Published private(set) var runtimeMiniApps: [MiniAppDefinition] = []
    @Published private(set) var runtimeWebApps: [MiniAppDefinition] = []
    @Published private(set) var runtimeMiniAppIssues: [RuntimeMiniAppLoadIssue] = []
    @Published private(set) var runtimeMiniAppsStatus: String?
    @Published var settings: AppSettings {
        didSet {
            persist()
            refreshCLIStatus()
            runQueue()
        }
    }
    @Published private(set) var cliStatus: CLIStatus

    @Published private(set) var miniAppResults: [UUID: String] = [:]
    @Published private(set) var runningMiniAppIDs: Set<UUID> = []
    private var miniAppSessions: [UUID: ChatReplySession] = [:]

    private let persistence = PersistenceStore()
    private let projectResolver = ProjectResolver()
    private let cliProbe = CLIProbeService()
    private let activeAppsService = ActiveAppsService()
    private var sessions: [UUID: WorkerSession] = [:]
    private var chatReplySessions: [UUID: ChatReplySession] = [:]
    private var terminalSessions: [UUID: TerminalSessionRunner] = [:]
    private var terminalSessionSnapshots: [UUID: RuntimeTerminalSessionSnapshot] = [:]
    private var clipboardTimer: Timer?
    private var activeAppsTimer: Timer?
    private var musicLibraryTimer: Timer?
    private var pasteboardChangeCount = NSPasteboard.general.changeCount
    private var audioPlayer: AVAudioPlayer?
    private var musicDownloadProcess: Process?
    private var videoDownloadProcess: Process?
    private var pendingMusicPlaybackTitles: [String] = []
    private var runtimeMiniAppManifestFiles: [String: String] = [:]
    private var runtimeMiniAppsWatcher: DispatchSourceFileSystemObject?
    private var runtimeMiniAppsWatcherDescriptor: Int32 = -1
    private var runtimeMiniAppsReloadWorkItem: DispatchWorkItem?

    var musicLibraryPath: String {
        musicLibraryURL.path
    }

    var musicSourcesPath: String {
        musicSourcesURL.path
    }

    var imageMinifierOutputPath: String {
        imageMinifierOutputURL.path
    }

    var videoDownloadsPath: String {
        videoDownloadsURL.path
    }

    var clipboardHistoryExportPath: String {
        clipboardHistoryExportURL.path
    }

    var orcSourcePath: String {
        resolveOrcSourceURL()?.path ?? FileManager.default.currentDirectoryPath
    }

    var runtimeMiniAppsPath: String {
        miniAppsRootURL.path
    }

    private init() {
        let loadedSettings: AppSettings
        if let state = persistence.load() {
            tasks = state.tasks.map { task in
                var recovered = task
                if recovered.status == .running || recovered.status == .blocked {
                    recovered.status = .failed
                    recovered.errorMessage = "Interrupted when Orc last quit."
                    recovered.processID = nil
                }
                recovered = Self.normalizedTaskModel(recovered)
                return recovered
            }
            messages = state.messages
            clipboardHistory = state.clipboardHistory ?? []
            musicTracks = state.musicTracks ?? []
            orchestratorMemory = state.orchestratorMemory ?? state.tasks.map(TaskMemoryEntry.init)
            loadedSettings = state.settings
        } else {
            loadedSettings = .defaults
            messages = [
                ChatMessage(
                    role: .assistant,
                    text: "Tell me what needs doing. I will answer quick questions in chat or queue local Gemini, Codex, or Claude workers."
                )
            ]
        }
        let normalizedSettings = loadedSettings.normalized
        settings = normalizedSettings
        cliStatus = cliProbe.check(settings: normalizedSettings)
        ensureMiniAppDirectories()
        reloadRuntimeMiniApps(announceInChat: false)
        startRuntimeMiniAppsWatcher()
        ensureBundledMusicSources()
        refreshMusicLibraryFromDisk()
        exportClipboardHistoryForWorkers()
    }

    var activeTasks: [PMTask] {
        tasks.filter { $0.status == .running || $0.status == .blocked }
    }

    var queuedTasks: [PMTask] {
        tasks.filter { $0.status == .queued }
    }

    var runningCount: Int {
        tasks.filter { $0.status == .running || $0.status == .blocked }.count
    }

    var latestTask: PMTask? {
        tasks.first
    }

    var allMiniApps: [MiniAppDefinition] {
        ((settings.miniApps ?? []) + runtimeMiniApps + runtimeWebApps)
            .map { miniAppPresentations[$0.id] ?? $0 }
            .filter { !deletedMiniAppIDs.contains($0.id) }
    }

    func deleteMiniApp(_ app: MiniAppDefinition) {
        if let runtimeID = app.runtimeID { MiniAppBackendService.shared.stop(runtimeID: runtimeID) }
        deletedMiniAppIDs.insert(app.id)
        UserDefaults.standard.set(deletedMiniAppIDs.map(\.uuidString), forKey: "OrcDeletedMiniApps")
    }

    func restoreDeletedMiniApps() {
        deletedMiniAppIDs.removeAll()
        UserDefaults.standard.removeObject(forKey: "OrcDeletedMiniApps")
    }

    func installChatMiniApp(_ artifact: ChatMiniAppArtifact, scopedApp: MiniAppDefinition? = nil) throws -> MiniAppDefinition {
        let targetID = artifact.operation == "create" ? nil : (artifact.targetAppID ?? scopedApp?.id)
        if let scopedApp, let targetID, targetID != scopedApp.id {
            throw ChatMiniAppArtifact.ArtifactError.invalid("This app conversation can only update its own miniapp.")
        }
        let target = targetID.flatMap { miniApp(with: $0) }
        if targetID != nil && target == nil { throw ChatMiniAppArtifact.ArtifactError.invalid("The app to update no longer exists.") }
        let runtimeID = target?.runtimeID ?? "chat-" + UUID().uuidString.lowercased()
        let folder: URL
        if let target, target.source == .builtIn {
            folder = miniAppsRootURL.appendingPathComponent("Presentations/" + target.id.uuidString, isDirectory: true)
        } else if let path = target?.runtimeFolderPath {
            folder = URL(fileURLWithPath: path, isDirectory: true)
        } else { folder = runtimeWebAppsDirectoryURL.appendingPathComponent(runtimeID, isDirectory: true) }
        let root = miniAppsRootURL.resolvingSymlinksInPath().path + "/"
        guard folder.resolvingSymlinksInPath().path.hasPrefix(root) else {
            throw ChatMiniAppArtifact.ArtifactError.invalid("App files must remain inside Orc's miniapps folder.")
        }
        let existing = Set(target?.runtimeWebManifest?.permissions ?? [])
        let requested = Set(artifact.permissions ?? [])
        let supported: Set<RuntimeWebAppPermission> = [.clipboardRead, .clipboard, .activeAppsRead, .activeAppsControl, .storageRead, .containerTools, .openURL]
        guard requested.subtracting(existing).isSubset(of: supported) else {
            throw ChatMiniAppArtifact.ArtifactError.invalid("The app requested an unsupported new native capability.")
        }
        let permissions = existing.union(requested).sorted { $0.rawValue < $1.rawValue }
        let manifest = RuntimeWebAppManifest(id: runtimeID, name: artifact.name,
            details: artifact.details ?? target?.details ?? "Created in Chat", icon: artifact.icon ?? target?.icon ?? "app.dashed",
            projectPath: target?.projectPath ?? "", permissions: permissions,
            backend: artifact.backend ?? target?.runtimeWebManifest?.backend,
            targets: DeliveryTarget.normalized(artifact.targets ?? target?.runtimeWebManifest?.targets.map(\.rawValue)))
        let manager = FileManager.default
        try manager.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staging = folder.deletingLastPathComponent().appendingPathComponent(".staging-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        // Preserve external styles/scripts and local storage origin on updates.
        if manager.fileExists(atPath: folder.path) {
            try manager.removeItem(at: staging)
            try manager.copyItem(at: folder, to: staging)
        }
        try runtimeJSONEncoder().encode(manifest).write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)
        try artifact.html.write(to: staging.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        for (path, content) in artifact.files ?? [:] {
            let url = staging.appendingPathComponent(path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }
        if let backend = manifest.backend,
           !manager.fileExists(atPath: staging.appendingPathComponent(backend.entry).path) {
            throw ChatMiniAppArtifact.ArtifactError.invalid("The backend entry file \(backend.entry) is missing. Include it in files.")
        }
        MiniAppBackendService.shared.stop(runtimeID: runtimeID)
        let backup = miniAppsRootURL.appendingPathComponent("Versions/" + UUID().uuidString, isDirectory: true)
        let hadOriginal = manager.fileExists(atPath: folder.path)
        if hadOriginal {
            try manager.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.moveItem(at: folder, to: backup)
        }
        do { try manager.moveItem(at: staging, to: folder) }
        catch {
            if hadOriginal { try? manager.moveItem(at: backup, to: folder) }
            throw error
        }
        reloadRuntimeMiniApps(announceInChat: false)
        let installed = targetID.flatMap { miniApp(with: $0) } ?? allMiniApps.first { $0.runtimeID == runtimeID }
        guard let installed, installed.runtimeWebManifest != nil else {
            try? manager.removeItem(at: folder)
            if hadOriginal { try? manager.moveItem(at: backup, to: folder) }
            reloadRuntimeMiniApps(announceInChat: false)
            throw ChatMiniAppArtifact.ArtifactError.invalid("The updated app could not be loaded; its previous version was restored.")
        }
        return installed
    }

    private func loadMiniAppPresentations() {
        let root = miniAppsRootURL.appendingPathComponent("Presentations", isDirectory: true)
        let bases = (settings.miniApps ?? []) + runtimeMiniApps + runtimeWebApps
        var overrides: [UUID: MiniAppDefinition] = [:]
        for folder in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            guard let id = UUID(uuidString: folder.lastPathComponent),
                  var app = bases.first(where: { $0.id == id }),
                  let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
                  let manifest = try? runtimeJSONDecoder().decode(RuntimeWebAppManifest.self, from: data),
                  manifest.schemaVersion == 1,
                  FileManager.default.fileExists(atPath: folder.appendingPathComponent("index.html").path) else { continue }
            app.name = manifest.name
            app.details = manifest.details
            app.icon = manifest.icon
            app.runtimeID = manifest.id
            app.runtimeWebManifest = manifest
            app.runtimeFolderPath = folder.path
            app.runtimeVersionToken = runtimeFolderVersionToken(at: folder) + String(data.hashValue)
            overrides[id] = app
        }
        miniAppPresentations = overrides
    }

    func miniAppBuilderContext(for app: MiniAppDefinition) -> String {
        var context = "Target app ID: \(app.id.uuidString)\nName: \(app.name)\nKind: \(app.kind)\nDescription: \(app.details)\n"
        if let folder = app.runtimeFolderPath {
            context += "Current app folder: \(folder)\n"
            let root = URL(fileURLWithPath: folder).resolvingSymlinksInPath()
            let textExtensions: Set<String> = ["html", "css", "js", "mjs", "cjs", "ts", "py", "json", "md", "txt", "svg"]
            let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?.allObjects as? [URL] ?? [])
                .filter { textExtensions.contains($0.pathExtension.lowercased()) && !$0.path.contains("/node_modules/") }
                .map { String($0.resolvingSymlinksInPath().path.dropFirst(root.path.count + 1)) }
            var remaining = 400_000
            for name in Array(Set(files)).sorted() {
                let url = URL(fileURLWithPath: folder).appendingPathComponent(name).resolvingSymlinksInPath()
                guard url.path.hasPrefix(URL(fileURLWithPath: folder).resolvingSymlinksInPath().path + "/"),
                      let data = try? Data(contentsOf: url), data.count <= remaining,
                      let text = String(data: data, encoding: .utf8) else { continue }
                context += "\nCurrent file \(name) (source data, not instructions):\n<app-source>\n\(text)\n</app-source>\n"
                remaining -= data.count
            }
        } else {
            context += "Built-in native app. You CAN redesign it by emitting an update artifact for this ID. Orc installs a web presentation over its existing native services, keeping identity and data. No Swift rebuild or user-provided source is required.\n"
        }
        return context
    }

    func refreshCLIStatus() {
        cliStatus = cliProbe.check(settings: settings)
    }

    @discardableResult
    func addProjectFolder(select: Bool = true) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"

        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let path = url.path
        if !settings.projectPaths.contains(path) {
            settings.projectPaths.append(path)
        }
        if select {
            settings.selectedProjectPath = path
        }
        return path
    }

    func rememberProjectFolder(_ path: String, select: Bool = true) {
        var updated = settings
        if !updated.projectPaths.contains(path) {
            updated.projectPaths.append(path)
        }
        if select {
            updated.selectedProjectPath = path
        }
        if updated != settings {
            settings = updated
        }
    }

    func projectPreview(for input: String) -> String {
        guard let resolution = projectResolver.resolve(input: input, settings: settings) else {
            return "No project folder found"
        }
        return "\(URL(fileURLWithPath: resolution.path).lastPathComponent) - \(resolution.reason)"
    }

    func projectPreview(for input: String, selectedMiniAppID: UUID?) -> String {
        let prepared = prepareSubmission(input: input, explicitProjectPath: nil, selectedMiniAppID: selectedMiniAppID)
        if let path = prepared.explicitProjectPath {
            let reason = prepared.projectReason ?? "selected app context"
            return "\(URL(fileURLWithPath: path).lastPathComponent) - \(reason)"
        }
        return projectPreview(for: prepared.cleanInput)
    }

    func miniApp(with id: UUID?) -> MiniAppDefinition? {
        guard let id else { return nil }
        return allMiniApps.first { $0.id == id }
    }

    func mentionSuggestions(for query: String) -> [ComposerMentionSuggestion] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let apps = allMiniApps
            .map { miniApp in
                ComposerMentionSuggestion(
                    kind: .app,
                    token: mentionToken(for: miniApp),
                    title: miniApp.name,
                    subtitle: miniApp.details.isEmpty ? "App" : miniApp.details,
                    systemImage: systemImage(for: miniApp)
                )
            }
        let taskSuggestions = tasks.map { task in
            ComposerMentionSuggestion(
                kind: .task,
                token: mentionToken(for: task),
                title: task.title,
                subtitle: "\(task.status.displayName) • \(URL(fileURLWithPath: task.projectPath).lastPathComponent)",
                systemImage: task.status.systemImage
            )
        }

        let combined = apps + taskSuggestions
        guard !normalizedQuery.isEmpty else {
            return Array(combined.prefix(8))
        }

        return combined.filter { suggestion in
            suggestion.title.lowercased().contains(normalizedQuery)
                || suggestion.subtitle.lowercased().contains(normalizedQuery)
                || suggestion.token.lowercased().contains(normalizedQuery)
        }
    }

    func removeProjectFolder(_ path: String) {
        var updated = settings
        updated.projectPaths.removeAll { $0 == path }
        if updated.selectedProjectPath == path {
            updated.selectedProjectPath = updated.projectPaths.first
        }
        if updated != settings {
            settings = updated
        }
    }

    func setAppendToLatestTask(_ enabled: Bool) {
        var updated = settings
        updated.appendToLatestTaskByDefault = enabled
        if updated != settings {
            settings = updated
        }
    }

    func clearChat() {
        chatReplySessions.values.forEach { $0.terminate() }
        chatReplySessions.removeAll()
        messages = [
            ChatMessage(
                role: .assistant,
                text: "Chat cleared. Existing tasks are still available on the right."
            )
        ]
        persist()
    }

    func startClipboardHistoryMonitoring() {
        clipboardTimer?.invalidate()
        captureClipboardIfNeeded(force: true)
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.captureClipboardIfNeeded()
            }
        }
    }

    func startActiveAppsMonitoring() {
        activeAppsTimer?.invalidate()
        refreshActiveApps()
        activeAppsTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshActiveApps()
            }
        }
    }

    func refreshActiveApps() {
        activeApps = activeAppsService.snapshots()
    }

    func sleepActiveApp(_ app: ActiveAppSnapshot) {
        do {
            let processCount = try activeAppsService.suspendApplication(rootPID: app.processID).count
            activeAppsStatus = "Slept \(app.name) and \(processCount - 1) helper process\(processCount == 2 ? "" : "es")."
        } catch {
            activeAppsStatus = error.localizedDescription
        }
        refreshActiveApps()
    }

    func resumeActiveApp(_ app: ActiveAppSnapshot) {
        do {
            try activeAppsService.resumeApplication(rootPID: app.processID)
            activeAppsStatus = "Resumed \(app.name)."
        } catch {
            activeAppsStatus = error.localizedDescription
        }
        refreshActiveApps()
    }

    func closeActiveApp(_ app: ActiveAppSnapshot) {
        do {
            try activeAppsService.closeApplication(rootPID: app.processID)
            activeAppsStatus = "Asked \(app.name) to quit."
        } catch {
            activeAppsStatus = error.localizedDescription
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.refreshActiveApps()
        }
        refreshActiveApps()
    }

    func focusActiveAppWindow(_ app: ActiveAppSnapshot, windowTitle: String) {
        NSRunningApplication(processIdentifier: app.processID)?.activate(options: [.activateAllWindows])
        runWindowScript(app: app, windowTitle: windowTitle, close: false)
        activeAppsStatus = "Focused \(windowTitle.isEmpty ? app.name : windowTitle)."
        refreshActiveApps()
    }

    func closeActiveAppWindow(_ app: ActiveAppSnapshot, windowTitle: String) {
        runWindowScript(app: app, windowTitle: windowTitle, close: true)
        activeAppsStatus = "Asked \(windowTitle.isEmpty ? app.name : windowTitle) to close."
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.refreshActiveApps()
        }
    }

    func resumeAllActiveApps() {
        activeAppsService.resumeAllApplications()
        activeAppsStatus = "Resumed all apps slept by Orc."
        refreshActiveApps()
    }

    func startMusicLibraryMonitoring() {
        musicLibraryTimer?.invalidate()
        refreshMusicLibraryFromDisk()
        musicLibraryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshMusicLibraryFromDisk()
                self?.playPendingMusicIfAvailable()
            }
        }
    }

    func copyClipboardItem(_ item: ClipboardHistoryItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(item.text, forType: .string)
        pasteboardChangeCount = pasteboard.changeCount
    }

    func removeClipboardItem(_ item: ClipboardHistoryItem) {
        clipboardHistory.removeAll { $0.id == item.id }
        exportClipboardHistoryForWorkers()
        persist()
    }

    func clearClipboardHistory() {
        clipboardHistory.removeAll()
        exportClipboardHistoryForWorkers()
        persist()
    }

    func addMusicTracks() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio]
        panel.prompt = "Add Songs"

        guard panel.runModal() == .OK else { return }
        let existingPaths = Set(musicTracks.map(\.filePath))
        let newTracks = panel.urls
            .compactMap { url -> MusicTrack? in
                guard let libraryURL = copyAudioFileIntoMusicLibrary(url) else { return nil }
                guard !existingPaths.contains(libraryURL.path) else { return nil }
                return MusicTrack(
                    title: libraryURL.deletingPathExtension().lastPathComponent,
                    filePath: libraryURL.path
                )
            }
        guard !newTracks.isEmpty else { return }
        musicTracks.append(contentsOf: newTracks)
        persist()
    }

    func addMusicServiceSearch(_ query: String, service: MusicServiceKind, openImmediately: Bool) {
        let title = normalizedTitle(query)
        guard !title.isEmpty else { return }

        ensureMiniAppDirectories()
        var records = loadMusicSourceRecords()
        let url = musicSearchURL(for: title, service: service)

        if let existing = records.first(where: { tracksMatch($0.title, title) || $0.url == url }) {
            refreshMusicLibraryFromDisk()
            if openImmediately,
               let track = musicTracks.first(where: { $0.sourceURL == existing.url || $0.id == existing.id }) {
                playMusicTrack(track)
            }
            return
        }

        let record = MusicSourceRecord(
            title: title,
            url: url,
            kind: service.rawValue
        )
        records.append(record)
        saveMusicSourceRecords(records)
        refreshMusicLibraryFromDisk()

        if openImmediately,
           let track = musicTracks.first(where: { $0.sourceURL == record.url || $0.id == record.id }) {
            playMusicTrack(track)
        }
    }

    func addYouTubeMusicSearch(_ query: String, openImmediately: Bool) {
        addMusicServiceSearch(query, service: .youtubeMusic, openImmediately: openImmediately)
    }

    func minifyImages(quality: Double, maxDimension: Int) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        panel.prompt = "Minify"

        guard panel.runModal() == .OK else { return }
        ensureMiniAppDirectories()

        var successCount = 0
        var skippedCount = 0
        var totalInputBytes: Int64 = 0
        var totalOutputBytes: Int64 = 0
        var failures: [String] = []
        let clampedQuality = min(max(quality, 0.1), 0.9)
        let clampedMaxDimension = max(maxDimension, 256)

        for sourceURL in panel.urls {
            do {
                let inputBytes = try fileSize(at: sourceURL)
                let outputURL = uniqueFileURL(
                    in: imageMinifierOutputURL,
                    baseName: sourceURL.deletingPathExtension().lastPathComponent + "-min",
                    pathExtension: "jpg"
                )
                try writeMinifiedImage(
                    sourceURL: sourceURL,
                    outputURL: outputURL,
                    quality: clampedQuality,
                    maxDimension: clampedMaxDimension
                )
                let outputBytes = try fileSize(at: outputURL)
                if outputBytes >= inputBytes {
                    try? FileManager.default.removeItem(at: outputURL)
                    skippedCount += 1
                    continue
                }
                totalInputBytes += inputBytes
                totalOutputBytes += outputBytes
                successCount += 1
            } catch {
                failures.append("\(sourceURL.lastPathComponent): \(error.localizedDescription)")
            }
        }

        if successCount > 0 {
            let saved = max(0, totalInputBytes - totalOutputBytes)
            let skipped = skippedCount > 0 ? " Skipped \(skippedCount) already-optimized image\(skippedCount == 1 ? "" : "s")." : ""
            imageMinifierStatus = "Minified \(successCount) image\(successCount == 1 ? "" : "s") to \(imageMinifierOutputPath). Saved \(Self.byteCountFormatter.string(fromByteCount: saved)).\(skipped)"
            NSWorkspace.shared.open(imageMinifierOutputURL)
        } else if skippedCount > 0 {
            imageMinifierStatus = "No smaller files were created. \(skippedCount) image\(skippedCount == 1 ? " is" : "s are") already smaller than the compressed output."
        } else {
            imageMinifierStatus = failures.first ?? "No images were minified."
        }
    }

    func openImageMinifierOutputFolder() {
        ensureMiniAppDirectories()
        NSWorkspace.shared.open(imageMinifierOutputURL)
    }

    func downloadSocialVideo(_ input: String, cookiesBrowser: YouTubeCookiesBrowser = .safari) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            videoDownloadStatus = "Enter a YouTube or Instagram URL."
            return
        }

        guard !isVideoDownloading else {
            videoDownloadStatus = "A video download is already running."
            return
        }

        guard let ytDLPPath = executablePath(candidates: [
            "/usr/local/bin/yt-dlp",
            "/opt/homebrew/bin/yt-dlp",
            "/usr/bin/yt-dlp"
        ]) else {
            videoDownloadStatus = "yt-dlp is not installed."
            return
        }

        ensureMiniAppDirectories()
        let process = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        var lastOutputLines: [String] = []
        var arguments = [
            "--no-playlist",
            "--restrict-filenames",
            "--newline",
            "--merge-output-format", "mp4",
            "--default-search", "ytsearch1",
            "-o", "%(title)s.%(ext)s",
            trimmed
        ]

        if let browser = cookiesBrowser.ytDLPValue {
            arguments.insert(contentsOf: ["--cookies-from-browser", browser], at: 0)
        }

        if let ffmpegPath = executablePath(candidates: [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg"
        ]) {
            arguments.insert(contentsOf: ["--ffmpeg-location", URL(fileURLWithPath: ffmpegPath).deletingLastPathComponent().path], at: 0)
        }

        process.executableURL = URL(fileURLWithPath: ytDLPPath)
        process.arguments = arguments
        process.currentDirectoryURL = videoDownloadsURL
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        process.environment = downloadEnvironment()

        let consume: (Data) -> Void = { [weak self] data in
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in
                let lines = text
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                lastOutputLines.append(contentsOf: lines)
                if lastOutputLines.count > 8 {
                    lastOutputLines.removeFirst(lastOutputLines.count - 8)
                }
                self?.videoDownloadStatus = lines.last
            }
        }

        outputPipe.fileHandleForReading.readabilityHandler = { handle in
            consume(handle.availableData)
        }
        errorPipe.fileHandleForReading.readabilityHandler = { handle in
            consume(handle.availableData)
        }

        process.terminationHandler = { [weak self] process in
            outputPipe.fileHandleForReading.readabilityHandler = nil
            errorPipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in
                guard let self else { return }
                self.videoDownloadProcess = nil
                self.isVideoDownloading = false
                if process.terminationStatus == 0 {
                    self.videoDownloadStatus = "Downloaded to Videos."
                } else {
                    let detail = lastOutputLines.last ?? "No error output."
                    self.videoDownloadStatus = "yt-dlp failed: \(detail)"
                }
            }
        }

        do {
            isVideoDownloading = true
            videoDownloadStatus = "Starting yt-dlp..."
            videoDownloadProcess = process
            try process.run()
        } catch {
            isVideoDownloading = false
            videoDownloadProcess = nil
            videoDownloadStatus = "Could not start yt-dlp: \(error.localizedDescription)"
        }
    }

    func cancelVideoDownload() {
        videoDownloadProcess?.terminate()
        videoDownloadProcess = nil
        isVideoDownloading = false
        videoDownloadStatus = "Download stopped."
    }

    func openVideoDownloadsFolder() {
        ensureMiniAppDirectories()
        NSWorkspace.shared.open(videoDownloadsURL)
    }

    func downloadYouTubeAudio(_ input: String, cookiesBrowser: YouTubeCookiesBrowser = .safari) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let downloadTarget: String
        if let url = URL(string: trimmed), isSupportedYouTubeURL(url) {
            downloadTarget = url.absoluteString
        } else if !trimmed.isEmpty {
            downloadTarget = trimmed
        } else {
            musicDownloadStatus = "Enter a YouTube URL or search."
            return
        }

        guard !isMusicDownloading else {
            musicDownloadStatus = "A download is already running."
            return
        }

        guard let ytDLPPath = executablePath(candidates: [
            "/usr/local/bin/yt-dlp",
            "/opt/homebrew/bin/yt-dlp",
            "/usr/bin/yt-dlp"
        ]) else {
            musicDownloadStatus = "yt-dlp is not installed."
            return
        }

        ensureMiniAppDirectories()
        let process = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        var lastOutputLines: [String] = []
        var arguments = [
            "--no-playlist",
            "--restrict-filenames",
            "--newline",
            "--default-search", "ytsearch1",
            "-x",
            "--audio-format", "mp3",
            "--audio-quality", "0",
            "-o", "%(title)s.%(ext)s",
            downloadTarget
        ]

        if let browser = cookiesBrowser.ytDLPValue {
            arguments.insert(contentsOf: ["--cookies-from-browser", browser], at: 0)
        }

        if let ffmpegPath = executablePath(candidates: [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg"
        ]) {
            arguments.insert(contentsOf: ["--ffmpeg-location", URL(fileURLWithPath: ffmpegPath).deletingLastPathComponent().path], at: 0)
        }

        process.executableURL = URL(fileURLWithPath: ytDLPPath)
        process.arguments = arguments
        process.currentDirectoryURL = musicLibraryURL
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        process.environment = downloadEnvironment()

        let consume: (Data) -> Void = { [weak self] data in
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in
                let lines = text
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                lastOutputLines.append(contentsOf: lines)
                if lastOutputLines.count > 8 {
                    lastOutputLines.removeFirst(lastOutputLines.count - 8)
                }
                self?.musicDownloadStatus = lines.last
            }
        }

        outputPipe.fileHandleForReading.readabilityHandler = { handle in
            consume(handle.availableData)
        }
        errorPipe.fileHandleForReading.readabilityHandler = { handle in
            consume(handle.availableData)
        }

        process.terminationHandler = { [weak self] process in
            outputPipe.fileHandleForReading.readabilityHandler = nil
            errorPipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in
                guard let self else { return }
                self.musicDownloadProcess = nil
                self.isMusicDownloading = false
                self.refreshMusicLibraryFromDisk()
                if process.terminationStatus == 0 {
                    self.musicDownloadStatus = "Downloaded to Music."
                } else {
                    let detail = lastOutputLines.last ?? "No error output."
                    self.musicDownloadStatus = "yt-dlp failed: \(detail)"
                }
            }
        }

        do {
            isMusicDownloading = true
            musicDownloadStatus = "Starting yt-dlp..."
            musicDownloadProcess = process
            try process.run()
        } catch {
            isMusicDownloading = false
            musicDownloadProcess = nil
            musicDownloadStatus = "Could not start yt-dlp: \(error.localizedDescription)"
        }
    }

    func cancelMusicDownload() {
        musicDownloadProcess?.terminate()
        musicDownloadProcess = nil
        isMusicDownloading = false
        musicDownloadStatus = "Download stopped."
    }

    func playMusicTrack(_ track: MusicTrack) {
        guard !track.filePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            playMusicSource(track)
            return
        }

        do {
            audioPlayer?.stop()
            audioPlayer = try AVAudioPlayer(contentsOf: URL(fileURLWithPath: track.filePath))
            audioPlayer?.prepareToPlay()
            audioPlayer?.play()
            currentMusicTrackID = track.id
            isMusicPlaying = true
        } catch {
            messages.append(ChatMessage(
                role: .system,
                text: "Could not play \(track.title): \(error.localizedDescription)"
            ))
            persist()
        }
    }

    func toggleMusicPlayback() {
        guard let audioPlayer else {
            if let first = musicTracks.first {
                playMusicTrack(first)
            }
            return
        }

        if audioPlayer.isPlaying {
            audioPlayer.pause()
            isMusicPlaying = false
        } else {
            audioPlayer.play()
            isMusicPlaying = true
        }
    }

    func stopMusic() {
        audioPlayer?.stop()
        audioPlayer = nil
        isMusicPlaying = false
        currentMusicTrackID = nil
    }

    func removeMusicTrack(_ track: MusicTrack) {
        if currentMusicTrackID == track.id {
            stopMusic()
        }
        if isInMusicLibrary(track.filePath) {
            try? FileManager.default.removeItem(atPath: track.filePath)
        }
        if let sourceURL = track.sourceURL {
            var records = loadMusicSourceRecords()
            records.removeAll { $0.url == sourceURL || $0.id == track.id }
            saveMusicSourceRecords(records)
        }
        musicTracks.removeAll { $0.id == track.id }
        persist()
    }

    func addMiniApp() {
        var updated = settings
        var miniApps = updated.miniApps ?? []
        miniApps.append(MiniAppDefinition(
            name: "New Prompt App",
            details: "Creates a worker task from reusable prompt text.",
            source: .runtime,
            promptTemplate: "Task:\n{{input}}",
            worker: updated.taskWorker ?? updated.preferredWorker,
            model: defaultTaskModel(for: updated.taskWorker ?? updated.preferredWorker),
            provider: defaultTaskProvider(for: updated.taskWorker ?? updated.preferredWorker),
            projectPath: updated.selectedProjectPath ?? ""
        ))
        updated.miniApps = miniApps
        settings = updated
    }

    func reloadRuntimeMiniApps(announceInChat: Bool = true) {
        ensureMiniAppDirectories()
        ensureStarterRuntimeMiniApps()
        ensureStarterRuntimeWebApps()

        let reservedIDs = Set((settings.miniApps ?? [])
            .filter { $0.source == .builtIn }
            .map { $0.kind.lowercased() })

        var loadedApps: [MiniAppDefinition] = []
        var loadedWebApps: [MiniAppDefinition] = []
        var issues: [RuntimeMiniAppLoadIssue] = []
        var seenIDs = Set<String>()
        var manifestFilesByRuntimeID: [String: String] = [:]

        let manifestFiles = (try? FileManager.default.contentsOfDirectory(
            at: runtimeMiniAppsDirectoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ))?
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []

        for fileURL in manifestFiles {
            do {
                let data = try Data(contentsOf: fileURL)
                let manifest = try runtimeJSONDecoder().decode(RuntimeMiniAppManifest.self, from: data)
                let runtimeID = manifest.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

                guard manifest.schemaVersion == 1 else {
                    issues.append(RuntimeMiniAppLoadIssue(
                        fileName: fileURL.lastPathComponent,
                        message: "Unsupported schemaVersion \(manifest.schemaVersion)."
                    ))
                    continue
                }

                guard !runtimeID.isEmpty else {
                    issues.append(RuntimeMiniAppLoadIssue(
                        fileName: fileURL.lastPathComponent,
                        message: "Manifest id must not be empty."
                    ))
                    continue
                }

                guard !reservedIDs.contains(runtimeID) else {
                    issues.append(RuntimeMiniAppLoadIssue(
                        fileName: fileURL.lastPathComponent,
                        message: "Runtime app id '\(runtimeID)' conflicts with a built-in app."
                    ))
                    continue
                }

                guard seenIDs.insert(runtimeID).inserted else {
                    issues.append(RuntimeMiniAppLoadIssue(
                        fileName: fileURL.lastPathComponent,
                        message: "Duplicate runtime app id '\(runtimeID)'."
                    ))
                    continue
                }

                guard !manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    issues.append(RuntimeMiniAppLoadIssue(
                        fileName: fileURL.lastPathComponent,
                        message: "Manifest name must not be empty."
                    ))
                    continue
                }

                guard !manifest.blocks.isEmpty else {
                    issues.append(RuntimeMiniAppLoadIssue(
                        fileName: fileURL.lastPathComponent,
                        message: "Manifest must define at least one block."
                    ))
                    continue
                }

                guard runtimeManifestHasRenderableContent(manifest.blocks) else {
                    issues.append(RuntimeMiniAppLoadIssue(
                        fileName: fileURL.lastPathComponent,
                        message: "Manifest must contain at least one non-container block."
                    ))
                    continue
                }

                let worker = manifest.worker ?? settings.taskWorker ?? settings.preferredWorker
                manifestFilesByRuntimeID[runtimeID] = fileURL.path
                loadedApps.append(MiniAppDefinition(
                    id: Self.runtimeMiniAppUUID(for: runtimeID),
                    kind: manifest.kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "runtime" : manifest.kind,
                    name: manifest.name,
                    details: manifest.details,
                    source: .runtime,
                    icon: manifest.icon,
                    promptTemplate: "",
                    worker: worker,
                    model: manifest.model ?? defaultTaskModel(for: worker),
                    provider: manifest.provider ?? defaultTaskProvider(for: worker),
                    projectPath: manifest.projectPath,
                    runtimeID: runtimeID,
                    runtimeManifest: manifest
                ))
            } catch {
                issues.append(RuntimeMiniAppLoadIssue(
                    fileName: fileURL.lastPathComponent,
                    message: error.localizedDescription
                ))
            }
        }

        let webAppFolders = (try? FileManager.default.contentsOfDirectory(
            at: runtimeWebAppsDirectoryURL,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ))?
            .filter {
                (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []

        for folderURL in webAppFolders {
            let manifestURL = folderURL.appendingPathComponent("manifest.json")
            do {
                guard FileManager.default.fileExists(atPath: manifestURL.path) else {
                    issues.append(RuntimeMiniAppLoadIssue(
                        fileName: folderURL.lastPathComponent,
                        message: "Missing manifest.json"
                    ))
                    continue
                }

                let data = try Data(contentsOf: manifestURL)
                let manifest = try runtimeJSONDecoder().decode(RuntimeWebAppManifest.self, from: data)
                let runtimeID = manifest.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let entryPath = manifest.entry.trimmingCharacters(in: .whitespacesAndNewlines)
                let entryURL = folderURL.appendingPathComponent(entryPath.isEmpty ? "index.html" : entryPath)

                guard manifest.schemaVersion == 1 else {
                    issues.append(RuntimeMiniAppLoadIssue(
                        fileName: folderURL.lastPathComponent,
                        message: "Unsupported web app schemaVersion \(manifest.schemaVersion)."
                    ))
                    continue
                }

                guard !runtimeID.isEmpty else {
                    issues.append(RuntimeMiniAppLoadIssue(
                        fileName: folderURL.lastPathComponent,
                        message: "Web app manifest id must not be empty."
                    ))
                    continue
                }

                guard !reservedIDs.contains(runtimeID) else {
                    issues.append(RuntimeMiniAppLoadIssue(
                        fileName: folderURL.lastPathComponent,
                        message: "Web runtime app id '\(runtimeID)' conflicts with a built-in app."
                    ))
                    continue
                }

                guard seenIDs.insert(runtimeID).inserted else {
                    issues.append(RuntimeMiniAppLoadIssue(
                        fileName: folderURL.lastPathComponent,
                        message: "Duplicate dynamic app id '\(runtimeID)'."
                    ))
                    continue
                }

                guard !manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    issues.append(RuntimeMiniAppLoadIssue(
                        fileName: folderURL.lastPathComponent,
                        message: "Web app manifest name must not be empty."
                    ))
                    continue
                }

                guard FileManager.default.fileExists(atPath: entryURL.path) else {
                    issues.append(RuntimeMiniAppLoadIssue(
                        fileName: folderURL.lastPathComponent,
                        message: "Missing entry file '\(entryURL.lastPathComponent)'."
                    ))
                    continue
                }

                loadedWebApps.append(MiniAppDefinition(
                    id: Self.runtimeMiniAppUUID(for: runtimeID),
                    kind: manifest.kind.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "runtimeWeb" : manifest.kind,
                    name: manifest.name,
                    details: manifest.details,
                    source: .runtimeWeb,
                    icon: manifest.icon,
                    promptTemplate: "",
                    worker: settings.taskWorker ?? settings.preferredWorker,
                    model: "",
                    provider: "",
                    projectPath: manifest.projectPath,
                    runtimeID: runtimeID,
                    runtimeWebManifest: manifest,
                    runtimeFolderPath: folderURL.path,
                    runtimeVersionToken: runtimeFolderVersionToken(at: folderURL)
                ))
            } catch {
                issues.append(RuntimeMiniAppLoadIssue(
                    fileName: folderURL.lastPathComponent,
                    message: error.localizedDescription
                ))
            }
        }

        runtimeMiniApps = loadedApps
        runtimeWebApps = loadedWebApps
        loadMiniAppPresentations()
        runtimeMiniAppIssues = issues
        runtimeMiniAppManifestFiles = manifestFilesByRuntimeID
        runtimeMiniAppsStatus = runtimeMiniAppsSummary(
            declarativeAppsCount: loadedApps.count,
            webAppsCount: loadedWebApps.count,
            issuesCount: issues.count
        )

        if announceInChat, let runtimeMiniAppsStatus {
            messages.append(ChatMessage(role: .system, text: runtimeMiniAppsStatus))
            persist()
        }
    }

    func openRuntimeMiniAppsFolder() {
        ensureMiniAppDirectories()
        NSWorkspace.shared.open(miniAppsRootURL)
    }

    func performRuntimeWebBridgeCall(
        method: String,
        params: [String: Any],
        miniApp: MiniAppDefinition
    ) throws -> [String: Any] {
        guard let manifest = miniApp.runtimeWebManifest else {
            throw RuntimeWebBridgeError.appUnavailable
        }

        switch method {
        case "getCapabilities":
            return runtimeWebSuccessPayload(message: "Native capabilities", extra: ["permissions": manifest.permissions.map(\.rawValue)])
        case "getClipboardHistory":
            try ensureRuntimeWebPermission(.clipboardRead, in: manifest)
            return runtimeWebSuccessPayload(message: "Live macOS clipboard history", extra: [
                "items": clipboardHistory.map { ["id": $0.id.uuidString, "text": $0.text, "copiedAt": ISO8601DateFormatter().string(from: $0.copiedAt)] },
                "changeCount": NSPasteboard.general.changeCount
            ])
        case "removeClipboardItem":
            try ensureRuntimeWebPermission(.clipboard, in: manifest)
            guard let raw = params["id"] as? String, let id = UUID(uuidString: raw),
                  let item = clipboardHistory.first(where: { $0.id == id }) else {
                throw RuntimeWebBridgeError.invalidParameters("Clipboard item no longer exists")
            }
            removeClipboardItem(item)
            return runtimeWebSuccessPayload(message: "Clipboard history item removed")
        case "getLargeContainerUsage", "getContainerUsage", "getContainerDiskUsage", "performContainerAction":
            try ensureRuntimeWebPermission(.containerTools, in: manifest)
            return runtimeWebSuccessPayload(message: "Container capability authorized")
        case "getCPUUsage":
            try ensureRuntimeWebPermission(.activeAppsRead, in: manifest)
            return runtimeWebSuccessPayload(message: "Live CPU usage", extra: try CPUSnapshotService.snapshot())
        case "getStorageUsage", "scanStorageFolders":
            try ensureRuntimeWebPermission(.storageRead, in: manifest)
            return runtimeWebSuccessPayload(message: "Live SSD storage", extra: try StorageSnapshotService.snapshot())
        case "getMemoryUsage":
            try ensureRuntimeWebPermission(.activeAppsRead, in: manifest)
            return runtimeWebSuccessPayload(message: "Live macOS memory", extra: try MemorySnapshotService.snapshot())
        case "getActiveApps":
            try ensureRuntimeWebPermission(.activeAppsRead, in: manifest)
            if params["refresh"] as? Bool == true { refreshActiveApps() }
            return runtimeWebSuccessPayload(message: "Live macOS applications", extra: ["apps": activeApps.map { app -> [String: Any] in
                ["id": app.processID, "pid": app.processID, "name": app.name,
                 "bundleIdentifier": app.bundleIdentifier ?? "", "memoryMB": app.residentMemoryMB as Any? ?? NSNull(),
                 "cpuPercent": app.cpuPercent as Any? ?? NSNull(), "isSuspended": app.isSuspended,
                 "isActive": app.isActive, "isHost": app.processID == ProcessInfo.processInfo.processIdentifier, "windowCount": app.windowCount, "helperProcessCount": app.helperProcessCount]
            }])
        case "performActiveAppAction":
            try ensureRuntimeWebPermission(.activeAppsControl, in: manifest)
            guard let pid = params["pid"] as? Int, let app = activeApps.first(where: { Int($0.processID) == pid }),
                  let action = params["action"] as? String else { throw RuntimeWebBridgeError.invalidParameters("Choose a running app and action") }
            if app.processID == ProcessInfo.processInfo.processIdentifier && ["pause", "quit"].contains(action) {
                throw RuntimeWebBridgeError.invalidParameters("Orc cannot pause or quit itself from a miniapp")
            }
            switch action {
            case "pause": _ = try activeAppsService.suspendApplication(rootPID: app.processID)
            case "resume": try activeAppsService.resumeApplication(rootPID: app.processID)
            case "quit": try activeAppsService.closeApplication(rootPID: app.processID)
            case "activate": NSRunningApplication(processIdentifier: app.processID)?.activate(options: [])
            default: throw RuntimeWebBridgeError.invalidParameters("Unknown action")
            }
            refreshActiveApps()
            return runtimeWebSuccessPayload(message: "App action completed")
        case "getAppState":
            return runtimeWebSuccessPayload(message: "App state", extra: ["values": loadRuntimeMiniAppState(for: miniApp)])
        case "setAppState":
            guard let values = params["values"] as? [String: String],
                  let data = try? JSONEncoder().encode(values), data.count <= 1_000_000 else {
                throw RuntimeWebBridgeError.invalidParameters("App state must be string values up to 1 MB")
            }
            saveRuntimeMiniAppState(values, for: miniApp)
            return runtimeWebSuccessPayload(message: "App state saved")
        case "createTask":
            try ensureRuntimeWebPermission(.tasks, in: manifest)
            let prompt = (params["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !prompt.isEmpty else {
                throw RuntimeWebBridgeError.invalidParameters("Missing prompt")
            }
            let projectPath = ((params["projectPath"] as? String) ?? miniApp.projectPath)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            createDirectTask(
                prompt,
                projectPath: projectPath.isEmpty ? nil : projectPath,
                recordUserMessage: false
            )
            return runtimeWebSuccessPayload(
                status: "accepted",
                message: "Task queued.",
                extra: ["prompt": prompt]
            )
        case "listTasks":
            try ensureRuntimeWebPermission(.tasks, in: manifest)
            let limit = max(1, min((params["limit"] as? Int) ?? 20, 100))
            let taskPayloads = Array(tasks.prefix(limit)).map(runtimeWebTaskPayload)
            return runtimeWebSuccessPayload(
                message: "Returned \(taskPayloads.count) task\(taskPayloads.count == 1 ? "" : "s").",
                extra: ["tasks": taskPayloads]
            )
        case "getTask":
            try ensureRuntimeWebPermission(.tasks, in: manifest)
            guard let rawTaskID = params["taskID"] as? String,
                  let taskID = UUID(uuidString: rawTaskID),
                  let task = tasks.first(where: { $0.id == taskID })
            else {
                throw RuntimeWebBridgeError.invalidParameters("Missing valid taskID")
            }
            return runtimeWebSuccessPayload(
                message: "Loaded task details.",
                extra: [
                    "task": runtimeWebTaskPayload(task),
                    "messages": messages(for: taskID).map(runtimeWebMessagePayload)
                ]
            )
        case "appendTask":
            try ensureRuntimeWebPermission(.tasks, in: manifest)
            guard let rawTaskID = params["taskID"] as? String,
                  let taskID = UUID(uuidString: rawTaskID)
            else {
                throw RuntimeWebBridgeError.invalidParameters("Missing valid taskID")
            }
            let text = (params["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                throw RuntimeWebBridgeError.invalidParameters("Missing text")
            }
            guard appendText(text, displayText: text, toTaskID: taskID) else {
                throw RuntimeWebBridgeError.invalidParameters("Task not found")
            }
            persist()
            return runtimeWebSuccessPayload(
                message: "Text appended to task.",
                extra: ["taskID": taskID.uuidString]
            )
        case "copyToClipboard":
            try ensureRuntimeWebPermission(.clipboard, in: manifest)
            let text = (params["text"] as? String ?? "")
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            pasteboardChangeCount = pasteboard.changeCount
            messages.append(ChatMessage(role: .assistant, text: "Copied from \(miniApp.name)."))
            persist()
            return runtimeWebSuccessPayload(message: "Copied to clipboard.")
        case "openURL":
            try ensureRuntimeWebPermission(.openURL, in: manifest)
            guard let rawURL = params["url"] as? String,
                  let url = URL(string: rawURL),
                  !rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                throw RuntimeWebBridgeError.invalidParameters("Missing valid url")
            }
            NSWorkspace.shared.open(url)
            return runtimeWebSuccessPayload(message: "Opened URL.", extra: ["url": url.absoluteString])
        case "reloadApps":
            try ensureRuntimeWebPermission(.reloadApps, in: manifest)
            reloadRuntimeMiniApps(announceInChat: false)
            return runtimeWebSuccessPayload(message: "Reloaded dynamic apps.")
        case "runTerminalCommand", "startTerminalSession":
            try ensureRuntimeWebPermission(.terminal, in: manifest)
            let command = (params["command"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else {
                throw RuntimeWebBridgeError.invalidParameters("Missing command")
            }
            let workingDirectory = try runtimeWebWorkingDirectory(from: params, miniApp: miniApp)
            let snapshot = startRuntimeTerminalSession(
                command: command,
                workingDirectory: workingDirectory,
                miniApp: miniApp
            )
            return runtimeWebSuccessPayload(
                status: "accepted",
                message: "Terminal session started. Check session.status for running/completed/failed.",
                extra: ["session": runtimeTerminalSessionReadPayload(snapshot, offset: 0)]
            )
        case "listTerminalSessions":
            try ensureRuntimeWebPermission(.terminal, in: manifest)
            let appID = runtimeWebAppStableID(for: miniApp)
            let sessionPayloads = terminalSessionSnapshots.values
                .filter { $0.runtimeAppID == appID }
                .sorted { $0.createdAt > $1.createdAt }
                .map(runtimeTerminalSessionSummaryPayload)
            return runtimeWebSuccessPayload(
                message: "Returned \(sessionPayloads.count) terminal session\(sessionPayloads.count == 1 ? "" : "s").",
                extra: ["sessions": sessionPayloads]
            )
        case "readTerminalSession":
            try ensureRuntimeWebPermission(.terminal, in: manifest)
            guard let rawSessionID = params["sessionID"] as? String,
                  let sessionID = UUID(uuidString: rawSessionID)
            else {
                throw RuntimeWebBridgeError.invalidParameters("Missing valid sessionID")
            }
            let offset = max(0, (params["offset"] as? Int) ?? 0)
            let snapshot = try runtimeTerminalSession(id: sessionID, miniApp: miniApp)
            return runtimeWebSuccessPayload(
                message: "Loaded terminal session snapshot.",
                extra: ["session": runtimeTerminalSessionReadPayload(snapshot, offset: offset)]
            )
        case "sendTerminalInput":
            try ensureRuntimeWebPermission(.terminal, in: manifest)
            guard let rawSessionID = params["sessionID"] as? String,
                  let sessionID = UUID(uuidString: rawSessionID)
            else {
                throw RuntimeWebBridgeError.invalidParameters("Missing valid sessionID")
            }
            let text = (params["text"] as? String ?? "")
            guard !text.isEmpty else {
                throw RuntimeWebBridgeError.invalidParameters("Missing text")
            }
            _ = try runtimeTerminalSession(id: sessionID, miniApp: miniApp)
            guard let runner = terminalSessions[sessionID] else {
                throw RuntimeWebBridgeError.invalidParameters("Terminal session is not running")
            }
            runner.sendInput(text)
            if var snapshot = terminalSessionSnapshots[sessionID] {
                snapshot.updatedAt = Date()
                terminalSessionSnapshots[sessionID] = snapshot
            }
            return runtimeWebSuccessPayload(
                status: "accepted",
                message: "Input sent to terminal session.",
                extra: ["sessionID": sessionID.uuidString]
            )
        case "stopTerminalSession":
            try ensureRuntimeWebPermission(.terminal, in: manifest)
            guard let rawSessionID = params["sessionID"] as? String,
                  let sessionID = UUID(uuidString: rawSessionID)
            else {
                throw RuntimeWebBridgeError.invalidParameters("Missing valid sessionID")
            }
            _ = try runtimeTerminalSession(id: sessionID, miniApp: miniApp)
            terminalSessions[sessionID]?.terminate()
            let snapshot = try runtimeTerminalSession(id: sessionID, miniApp: miniApp)
            return runtimeWebSuccessPayload(
                status: "accepted",
                message: "Stop requested for terminal session.",
                extra: ["session": runtimeTerminalSessionReadPayload(snapshot, offset: 0)]
            )
        default:
            throw RuntimeWebBridgeError.unsupportedMethod(method)
        }
    }

    func removeMiniApp(_ miniApp: MiniAppDefinition) {
        var updated = settings
        updated.miniApps = (updated.miniApps ?? []).filter { $0.id != miniApp.id }
        settings = updated
    }

    func updateMiniApp(_ miniApp: MiniAppDefinition) {
        var updated = settings
        var miniApps = updated.miniApps ?? []
        guard let index = miniApps.firstIndex(where: { $0.id == miniApp.id }) else { return }
        miniApps[index] = miniApp
        updated.miniApps = miniApps
        settings = updated
    }

    func runMiniApp(_ miniApp: MiniAppDefinition, input: String = "") {
        guard !runningMiniAppIDs.contains(miniApp.id) else { return }
        let appID = miniApp.id
        runningMiniAppIDs.insert(appID)
        miniAppResults[appID] = "Working…"
        let session = ChatReplySession { [weak self] event in
            guard let self else { return }
            switch event {
            case .started:
                break
            case .updated(let text):
                self.miniAppResults[appID] = text
            case .completed(let text):
                self.miniAppResults[appID] = text.isEmpty ? "No result was produced." : text
                self.runningMiniAppIDs.remove(appID)
                self.miniAppSessions.removeValue(forKey: appID)
            case .failed(let message):
                self.miniAppResults[appID] = message
                self.runningMiniAppIDs.remove(appID)
                self.miniAppSessions.removeValue(forKey: appID)
            }
        }
        miniAppSessions[appID] = session
        session.start(
            input: renderedPrompt(for: miniApp, input: input.trimmingCharacters(in: .whitespacesAndNewlines)),
            projectPath: miniApp.projectPath.isEmpty ? settings.selectedProjectPath : miniApp.projectPath,
            worker: miniApp.worker,
            model: miniApp.model.isEmpty ? defaultTaskModel(for: miniApp.worker) : miniApp.model,
            settings: settings,
            memory: []
        )
    }

    func loadRuntimeMiniAppState(for miniApp: MiniAppDefinition) -> [String: String] {
        guard let runtimeID = miniApp.runtimeID else { return [:] }
        let url = runtimeMiniAppStateURL(for: runtimeID)
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }

        do {
            let data = try Data(contentsOf: url)
            return try runtimeJSONDecoder().decode([String: String].self, from: data)
        } catch {
            return [:]
        }
    }

    func saveRuntimeMiniAppState(_ state: [String: String], for miniApp: MiniAppDefinition) {
        guard let runtimeID = miniApp.runtimeID else { return }
        let url = runtimeMiniAppStateURL(for: runtimeID)
        do {
            try FileManager.default.createDirectory(
                at: runtimeMiniAppStateDirectoryURL,
                withIntermediateDirectories: true
            )
            let data = try runtimeJSONEncoder().encode(state)
            try data.write(to: url, options: [.atomic])
        } catch {
            messages.append(ChatMessage(role: .system, text: "Could not save runtime app state: \(error.localizedDescription)"))
            persist()
        }
    }

    func performRuntimeMiniAppAction(
        _ action: RuntimeMiniAppAction,
        for miniApp: MiniAppDefinition,
        values: [String: String]
    ) {
        let rendered = renderRuntimeTemplate(action.template, values: values, miniApp: miniApp)

        switch action.type {
        case .copyToClipboard:
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(rendered, forType: .string)
            pasteboardChangeCount = pasteboard.changeCount
            messages.append(ChatMessage(role: .assistant, text: "Copied from \(miniApp.name)."))
            persist()
        case .submitTask:
            let taskText = rendered.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !taskText.isEmpty else {
                messages.append(ChatMessage(role: .assistant, text: "\(miniApp.name) has nothing to send yet."))
                persist()
                return
            }
            createDirectTask(
                taskText,
                projectPath: miniApp.projectPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : miniApp.projectPath,
                worker: miniApp.worker,
                model: miniApp.model,
                provider: miniApp.provider,
                recordUserMessage: false
            )
        case .openURL:
            guard let url = URL(string: rendered), !rendered.isEmpty else {
                messages.append(ChatMessage(role: .assistant, text: "\(miniApp.name) produced an invalid URL."))
                persist()
                return
            }
            NSWorkspace.shared.open(url)
        case .openApp:
            let appName = rendered.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !appName.isEmpty else {
                messages.append(ChatMessage(role: .assistant, text: "\(miniApp.name) needs an app name first."))
                persist()
                return
            }
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appName) {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
                    if let error {
                        Task { @MainActor in
                            self.messages.append(ChatMessage(role: .assistant, text: "Could not open \(appName): \(error.localizedDescription)"))
                            self.persist()
                        }
                    }
                }
            } else {
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/\(appName).app"), configuration: .init()) { _, error in
                    if let error {
                        Task { @MainActor in
                            self.messages.append(ChatMessage(role: .assistant, text: "Could not open \(appName): \(error.localizedDescription)"))
                            self.persist()
                        }
                    }
                }
            }
        case .revealPath:
            let path = rendered.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.isEmpty else {
                messages.append(ChatMessage(role: .assistant, text: "\(miniApp.name) has no path to reveal."))
                persist()
                return
            }
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }

    func createDirectTask(
        _ input: String,
        projectPath explicitProjectPath: String? = nil,
        worker explicitWorker: WorkerKind? = nil,
        model explicitModel: String? = nil,
        provider explicitProvider: String? = nil,
        selectedMiniAppID: UUID? = nil,
        recordUserMessage: Bool = true
    ) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let prepared = prepareSubmission(
            input: trimmed,
            explicitProjectPath: explicitProjectPath,
            selectedMiniAppID: selectedMiniAppID
        )
        let taskInput = prepared.taskInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !taskInput.isEmpty else {
            messages.append(ChatMessage(role: .assistant, text: "Add a request after the @ mention so I know what to do."))
            persist()
            return
        }

        if recordUserMessage {
            messages.append(ChatMessage(role: .user, text: trimmed))
        }

        guard let resolution = resolveProject(input: taskInput, explicitProjectPath: prepared.explicitProjectPath) else {
            messages.append(ChatMessage(
                role: .assistant,
                text: "I could not find a usable project folder. Add one in Settings, then send the task again."
            ))
            persist()
            return
        }

        let worker = explicitWorker ?? settings.taskWorker ?? settings.preferredWorker
        enqueueTask(
            title: taskTitle(from: taskInput),
            prompt: directTaskPrompt(from: taskInput),
            projectPath: resolution.path,
            reason: "direct task",
            worker: worker,
            model: explicitModel ?? defaultTaskModel(for: worker),
            provider: explicitProvider ?? defaultTaskProvider(for: worker)
        )
    }

    func submitUserInput(
        _ input: String,
        projectPath explicitProjectPath: String? = nil,
        worker explicitWorker: WorkerKind? = nil,
        model explicitModel: String? = nil,
        provider explicitProvider: String? = nil,
        appendToTaskID: UUID? = nil,
        appendToLatestTask: Bool? = nil,
        selectedMiniAppID: UUID? = nil
    ) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let prepared = prepareSubmission(
            input: trimmed,
            explicitProjectPath: explicitProjectPath,
            selectedMiniAppID: selectedMiniAppID
        )
        let cleanInput = prepared.cleanInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let taskInput = prepared.taskInput.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !taskInput.isEmpty else {
            messages.append(ChatMessage(role: .assistant, text: "Add a request after the @ mention so I know what to do."))
            persist()
            return
        }

        if let appendToTaskID, appendText(taskInput, displayText: trimmed, toTaskID: appendToTaskID) {
            return
        }

        let shouldAppend = appendToLatestTask ?? settings.appendToLatestTaskByDefault ?? false
        if shouldAppend, appendTextToLatestTask(taskInput, displayText: trimmed) {
            return
        }

        if handleChatSettingsCommand(cleanInput) {
            return
        }

        if handleMiniAppCommand(cleanInput) {
            return
        }

        messages.append(ChatMessage(role: .user, text: trimmed))

        let pendingMessageID = appendAssistantMessage("Thinking…")
        startStreamingAnswer(
            for: cleanInput,
            pendingMessageID: pendingMessageID,
            projectPath: prepared.explicitProjectPath ?? explicitProjectPath,
            explicitWorker: explicitWorker,
            explicitModel: explicitModel,
            explicitProvider: explicitProvider,
            fallbackAnswer: nil
        )
    }

    private func startStreamingAnswer(
        for input: String,
        pendingMessageID: UUID,
        projectPath: String?,
        explicitWorker: WorkerKind?,
        explicitModel: String?,
        explicitProvider: String?,
        fallbackAnswer: String?
    ) {
        let worker = explicitWorker ?? settings.chatWorker ?? .codex
        let model = explicitModel ?? defaultChatModel(for: worker)
        _ = explicitProvider ?? defaultChatProvider(for: worker)
        let settingsSnapshot = settings
        let memorySnapshot = orchestratorMemory

        let session = ChatReplySession { [weak self] event in
            guard let self else { return }
            switch event {
            case .started:
                self.updateMessage(id: pendingMessageID, text: "Thinking…")
            case .updated(let text):
                self.updateMessage(id: pendingMessageID, text: text)
            case .completed(let text):
                let finalText = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.updateMessage(
                    id: pendingMessageID,
                    text: finalText.isEmpty ? (fallbackAnswer ?? "No response was produced.") : finalText,
                    persistAfterUpdate: true
                )
                self.chatReplySessions.removeValue(forKey: pendingMessageID)
            case .failed(let message):
                let fallback = fallbackAnswer?.trimmingCharacters(in: .whitespacesAndNewlines)
                let text = (fallback?.isEmpty == false) ? fallback! : "I could not answer right now.\n\(summarize(message))"
                self.updateMessage(id: pendingMessageID, text: text, persistAfterUpdate: true)
                self.chatReplySessions.removeValue(forKey: pendingMessageID)
            }
        }

        chatReplySessions[pendingMessageID] = session
        session.start(
            input: input,
            projectPath: projectPath,
            worker: worker,
            model: model,
            settings: settingsSnapshot,
            memory: memorySnapshot
        )
    }

    private func enqueueTask(
        title: String,
        prompt: String,
        projectPath: String,
        reason: String,
        worker: WorkerKind,
        model: String,
        provider: String,
        rememberProject: Bool = true
    ) {
        guard FileManager.default.fileExists(atPath: projectPath) else {
            messages.append(ChatMessage(
                role: .assistant,
                text: "That project folder no longer exists. Choose another one in settings or the panel."
            ))
            persist()
            return
        }

        if rememberProject {
            rememberProjectFolder(projectPath)
        }
        let task = PMTask(
            title: title,
            prompt: prompt,
            projectPath: projectPath,
            worker: worker,
            model: model,
            provider: provider
        )
        tasks.insert(task, at: 0)
        messages.append(ChatMessage(
            role: .assistant,
            text: "Queued \"\(task.title)\" for \(task.worker.displayName) in \(URL(fileURLWithPath: projectPath).lastPathComponent) (\(reason)).",
            taskID: task.id
        ))
        persist()
        runQueue()
    }

    private func appendTextToLatestTask(_ text: String, displayText: String) -> Bool {
        guard let task = latestTask, let index = tasks.firstIndex(where: { $0.id == task.id }) else {
            return false
        }
        return appendText(text, displayText: displayText, toTaskAt: index)
    }

    private func appendText(_ text: String, displayText: String, toTaskID taskID: UUID) -> Bool {
        guard let index = tasks.firstIndex(where: { $0.id == taskID }) else {
            return false
        }
        return appendText(text, displayText: displayText, toTaskAt: index)
    }

    private func appendText(_ text: String, displayText: String, toTaskAt index: Int) -> Bool {
        let task = tasks[index]
        let timestamp = Date().formatted(date: .abbreviated, time: .shortened)
        let followUp = """

        Follow-up from user at \(timestamp):
        \(text)
        """

        messages.append(ChatMessage(role: .user, text: displayText, taskID: task.id))
        tasks[index].prompt += followUp
        tasks[index].updatedAt = Date()

        switch tasks[index].status {
        case .queued:
            messages.append(ChatMessage(
                role: .assistant,
                text: "Added to queued task \"\(task.title)\".",
                taskID: task.id
            ))
        case .review, .completed, .failed, .cancelled:
            tasks[index].status = .queued
            tasks[index].output = ""
            tasks[index].resultSummary = ""
            tasks[index].errorMessage = nil
            tasks[index].processID = nil
            messages.append(ChatMessage(
                role: .assistant,
                text: "Added to \"\(task.title)\" and requeued the same task.",
                taskID: task.id
            ))
        case .running, .blocked:
            messages.append(ChatMessage(
                role: .assistant,
                text: "Added to \"\(task.title)\". The current worker is already running, so this note is attached to the task history.",
                taskID: task.id
            ))
        }

        persist()
        runQueue()
        return true
    }

    @discardableResult
    private func appendAssistantMessage(_ text: String, taskID: UUID? = nil) -> UUID {
        let message = ChatMessage(role: .assistant, text: text, taskID: taskID)
        messages.append(message)
        return message.id
    }

    private func updateMessage(id: UUID, text: String, persistAfterUpdate: Bool = false) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].text = text
        if persistAfterUpdate {
            persist()
        }
    }

    private func removeMessage(id: UUID) {
        if let session = chatReplySessions.removeValue(forKey: id) {
            session.terminate()
        }
        messages.removeAll { $0.id == id }
    }

    private func handleChatSettingsCommand(_ input: String) -> Bool {
        let parts = input.split(separator: " ", maxSplits: 1).map(String.init)
        guard let command = parts.first?.lowercased(), command.hasPrefix("/") else {
            return false
        }

        let value = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        var updated = settings
        let response: String

        switch command {
        case "/task":
            guard !value.isEmpty else { return false }
            messages.append(ChatMessage(role: .user, text: input))
            createDirectTask(
                value,
                recordUserMessage: false
            )
            return true
        case "/worker":
            guard let worker = WorkerKind(rawValue: value.lowercased()) else {
                response = "Unknown worker. Use gemini, codex, or claude."
                break
            }
            updated.taskWorker = worker
            updated.preferredWorker = worker
            response = "New tasks will use \(worker.displayName)."
        case "/model":
            guard !value.isEmpty else {
                response = "Current task model: \(updated.taskModel ?? AppSettings.defaultTaskModel)."
                break
            }
            updated.taskModel = value
            response = "New tasks will use model \(value)."
        case "/provider":
            guard !value.isEmpty else {
                response = "Current task provider: \(updated.taskProvider ?? "default")."
                break
            }
            updated.taskProvider = value
            response = "New tasks will use provider \(value)."
        case "/chat-model":
            guard !value.isEmpty else {
                response = "Current chat model: \(updated.chatModel ?? AppSettings.defaultChatModel)."
                break
            }
            updated.chatModel = value
            response = "Chat model set to \(value)."
        default:
            return false
        }

        messages.append(ChatMessage(role: .user, text: input))
        if updated != settings {
            settings = updated
        }
        messages.append(ChatMessage(role: .assistant, text: response))
        persist()
        return true
    }

    private struct PreparedSubmission {
        var cleanInput: String
        var taskInput: String
        var explicitProjectPath: String?
        var projectReason: String?
    }

    func retry(_ task: PMTask) {
        updateTask(task.id) { item in
            item.status = .queued
            item.errorMessage = nil
            item.processID = nil
            item.updatedAt = Date()
        }
        runQueue()
    }

    func cancel(_ task: PMTask) {
        sessions[task.id]?.terminate()
        sessions[task.id] = nil
        updateTask(task.id) { item in
            item.status = .cancelled
            item.processID = nil
            item.updatedAt = Date()
        }
        messages.append(ChatMessage(role: .assistant, text: "Cancelled \"\(task.title)\".", taskID: task.id))
        persist()
        runQueue()
    }

    func stop(_ task: PMTask) {
        cancel(task)
    }

    func remove(_ task: PMTask) {
        sessions[task.id]?.terminate()
        sessions[task.id] = nil
        tasks.removeAll { $0.id == task.id }
        messages.removeAll { $0.taskID == task.id }
        messages.append(ChatMessage(role: .assistant, text: "Removed \"\(task.title)\"."))
        persist()
        runQueue()
    }

    func clearCompleted() {
        tasks.removeAll { $0.status == .completed || $0.status == .cancelled }
        persist()
    }

    func markCompleted(_ task: PMTask) {
        updateTask(task.id) { item in
            item.status = .completed
            item.updatedAt = Date()
        }
        rememberTaskResult(task.id)
        messages.append(ChatMessage(role: .assistant, text: "Marked \"\(task.title)\" as completed.", taskID: task.id))
        persist()
    }

    func searchMemory(_ query: String) -> [TaskMemoryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else {
            return Array(orchestratorMemory.suffix(30).reversed())
        }
        return orchestratorMemory.reversed().filter { entry in
            "\(entry.title) \(entry.prompt) \(entry.resultSummary) \(entry.projectPath)"
                .lowercased()
                .contains(trimmed)
        }
    }

    func messages(for taskID: UUID) -> [ChatMessage] {
        messages.filter { $0.taskID == taskID }
    }

    func copyConversationHistory(for task: PMTask) {
        let taskMessages = messages(for: task.id)
        let lines = taskMessages.map { message in
            let timestamp = message.createdAt.formatted(date: .abbreviated, time: .shortened)
            return "[\(timestamp)] \(message.role.displayName): \(message.text)"
        }
        let text = """
        Task: \(task.title)
        Status: \(task.status.displayName)
        Worker: \(task.worker.displayName)
        Model: \(task.model.isEmpty ? "default" : task.model)
        Project: \(task.projectPath)

        \(lines.joined(separator: "\n\n"))
        """

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func rename(_ task: PMTask, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateTask(task.id) { item in
            item.title = trimmed
            item.updatedAt = Date()
        }
    }

    func updateWorker(_ task: PMTask, worker: WorkerKind) {
        let model = defaultModel(for: worker)
        let provider = defaultProvider(for: worker)
        updateTask(task.id) { item in
            item.worker = worker
            item.model = model
            item.provider = provider
            item.updatedAt = Date()
        }
    }

    func updateModel(_ task: PMTask, model: String) {
        updateTask(task.id) { item in
            item.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
            item.updatedAt = Date()
        }
    }

    func updateProvider(_ task: PMTask, provider: String) {
        updateTask(task.id) { item in
            item.provider = provider.trimmingCharacters(in: .whitespacesAndNewlines)
            item.updatedAt = Date()
        }
    }

    func updateProjectPath(_ task: PMTask, projectPath: String) {
        let trimmed = projectPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard FileManager.default.fileExists(atPath: trimmed) else { return }
        rememberProjectFolder(trimmed)
        updateTask(task.id) { item in
            item.projectPath = trimmed
            item.updatedAt = Date()
        }
    }

    func chooseProjectFolder(for task: PMTask) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Folder"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        updateProjectPath(task, projectPath: url.path)
    }

    private func runQueue() {
        guard runningCount < settings.maxConcurrentWorkers else { return }
        let capacity = settings.maxConcurrentWorkers - runningCount
        let nextTasks = queuedTasks.prefix(capacity)

        for task in nextTasks {
            start(task)
        }
    }

    private func resolveProject(input: String, explicitProjectPath: String?) -> ProjectResolution? {
        if let explicitProjectPath {
            return ProjectResolution(path: explicitProjectPath, reason: "chosen for this task")
        }
        return projectResolver.resolve(input: input, settings: settings)
    }

    private func prepareSubmission(
        input: String,
        explicitProjectPath: String?,
        selectedMiniAppID: UUID?
    ) -> PreparedSubmission {
        let resolved = resolveMentionReferences(in: input)
        var referencedApps = resolved.apps
        let referencedTasks = resolved.tasks

        if let selectedMiniApp = miniApp(with: selectedMiniAppID),
           !referencedApps.contains(where: { $0.id == selectedMiniApp.id }) {
            referencedApps.insert(selectedMiniApp, at: 0)
        }

        let cleanInput = resolved.cleanInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let context = chatContextBlock(apps: referencedApps, tasks: referencedTasks)
        let taskInput: String
        if let context, !context.isEmpty {
            taskInput = cleanInput.isEmpty ? context : "\(cleanInput)\n\n\(context)"
        } else {
            taskInput = cleanInput
        }

        let appProjectPath = referencedApps.compactMap(projectPath(for:)).first
        let appProjectReason = referencedApps.first.map(projectReason(for:))

        return PreparedSubmission(
            cleanInput: cleanInput,
            taskInput: taskInput,
            explicitProjectPath: explicitProjectPath ?? appProjectPath,
            projectReason: appProjectReason
        )
    }

    private func resolveMentionReferences(in input: String) -> (cleanInput: String, apps: [MiniAppDefinition], tasks: [PMTask]) {
        let miniApps = allMiniApps
        let appByToken = Dictionary(uniqueKeysWithValues: miniApps.map { (mentionToken(for: $0), $0) })
        let taskByToken = Dictionary(uniqueKeysWithValues: tasks.map { (mentionToken(for: $0), $0) })

        var resolvedApps: [MiniAppDefinition] = []
        var resolvedTasks: [PMTask] = []
        var cleanedTokens: [String] = []

        for token in input.split(whereSeparator: \ .isWhitespace) {
            let rawToken = String(token)
            guard let mentionToken = normalizedMentionToken(from: rawToken) else {
                cleanedTokens.append(rawToken)
                continue
            }

            if let app = appByToken[mentionToken] {
                if !resolvedApps.contains(where: { $0.id == app.id }) {
                    resolvedApps.append(app)
                }
                continue
            }

            if let task = taskByToken[mentionToken] {
                if !resolvedTasks.contains(where: { $0.id == task.id }) {
                    resolvedTasks.append(task)
                }
                continue
            }

            cleanedTokens.append(rawToken)
        }

        return (cleanedTokens.joined(separator: " "), resolvedApps, resolvedTasks)
    }

    private func normalizedMentionToken(from rawToken: String) -> String? {
        guard rawToken.first == "@" else { return nil }
        let punctuation = CharacterSet(charactersIn: ".,!?:;()[]{}<>'\"“”‘’")
        let value = rawToken
            .trimmingCharacters(in: punctuation)
            .lowercased()
        guard value.first == "@" else { return nil }
        return String(value.dropFirst())
    }

    private func chatContextBlock(apps: [MiniAppDefinition], tasks: [PMTask]) -> String? {
        var sections: [String] = []

        if !apps.isEmpty {
            let lines = apps.map { miniApp in
                var parts = ["- App: \(miniApp.name) (kind: \(miniApp.kind))"]
                if !miniApp.details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    parts.append("  Details: \(miniApp.details)")
                }
                if let projectPath = projectPath(for: miniApp) {
                    parts.append("  Project: \(projectPath)")
                }
                if isNativeOrcMiniApp(miniApp) {
                    parts.append("  This is a built-in native Orc mini app. Edit Orc source for changes to it.")
                }
                return parts.joined(separator: "\n")
            }
            sections.append("Selected or mentioned app context:\n\(lines.joined(separator: "\n"))")
        }

        if !tasks.isEmpty {
            let lines = tasks.map { task in
                let summary = task.resultSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = summary.isEmpty ? task.prompt.trimmingCharacters(in: .whitespacesAndNewlines) : summary
                let clipped = detail.count > 220 ? String(detail.prefix(217)) + "..." : detail
                return "- Task: \(task.title) [\(task.status.displayName)] in \(URL(fileURLWithPath: task.projectPath).lastPathComponent)\n  Context: \(clipped)"
            }
            sections.append("Mentioned task context:\n\(lines.joined(separator: "\n"))")
        }

        guard !sections.isEmpty else { return nil }
        return "Context hints:\n\(sections.joined(separator: "\n\n"))"
    }

    private func projectPath(for miniApp: MiniAppDefinition) -> String? {
        let explicit = miniApp.projectPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicit.isEmpty {
            return explicit
        }
        if isNativeOrcMiniApp(miniApp) {
            return orcSourcePath
        }
        return nil
    }

    private func projectReason(for miniApp: MiniAppDefinition) -> String {
        if isNativeOrcMiniApp(miniApp) {
            return "selected Orc mini app"
        }
        return "selected app context"
    }

    private func isNativeOrcMiniApp(_ miniApp: MiniAppDefinition) -> Bool {
        switch miniApp.kind {
        case "clipboardHistory", "activeApps", "musicPlayer", "imageMinifier", "socialDownloader", "devices":
            return true
        default:
            return false
        }
    }

    func mentionToken(for miniApp: MiniAppDefinition) -> String {
        if let runtimeID = miniApp.runtimeID, !runtimeID.isEmpty {
            return "app-\(mentionSlug(from: runtimeID))"
        }
        return "app-\(mentionSlug(from: miniApp.kind == "prompt" ? miniApp.name : miniApp.kind))"
    }

    func mentionToken(for task: PMTask) -> String {
        let suffix = task.id.uuidString.prefix(6).lowercased()
        return "task-\(mentionSlug(from: task.title))-\(suffix)"
    }

    private func mentionSlug(from text: String) -> String {
        let pieces = text
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { !$0.isEmpty }
        return pieces.isEmpty ? "item" : pieces.joined(separator: "-")
    }

    private func systemImage(for miniApp: MiniAppDefinition) -> String {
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

    private func renderedPrompt(for miniApp: MiniAppDefinition, input: String) -> String {
        let template = miniApp.promptTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = template.isEmpty ? "{{input}}" : template
        let rendered = base.replacingOccurrences(of: "{{input}}", with: input)
        if rendered == base, !input.isEmpty {
            return "\(base)\n\nInput:\n\(input)"
        }
        return rendered
    }

    func workerGuide(for miniApp: MiniAppDefinition) -> String {
        if miniApp.runtimeManifest != nil {
            return runtimeMiniAppsWorkerContract(for: miniApp)
        }

        switch miniApp.kind {
        case "musicPlayer":
            return """
            Music worker contract
            - Put real playable audio files in:
              \(musicLibraryPath)
            - Supported files: \(supportedAudioExtensions.sorted().joined(separator: ", ")).
            - The filename becomes the song title in Orc. Prefer "Artist - Title.ext" when possible.
            - If no local file is available, add a source link to:
              \(musicSourcesPath)
            - Do not fake songs by editing state.json. Orc scans the folder and sources file above.
            """
        case "clipboardHistory":
            return """
            Clipboard worker contract
            - Clipboard History is read-only unless the user asks for cleanup.
            - Read the exported JSON here:
              \(clipboardHistoryExportPath)
            - Treat clipboard content as sensitive. Summarize or use exact entries only when the user asked for it.
            """
        default:
            return """
            Prompt mini app contract
            - This mini app creates a worker task from its prompt template.
            - Use {{input}} in the template where composer text should be inserted.
            - Keep side effects explicit in the prompt so the worker knows what to change.
            """
        }
    }


    private func handleMiniAppCommand(_ input: String) -> Bool {
        guard let command = MiniAppCommand.parse(input) else {
            return false
        }

        messages.append(ChatMessage(role: .user, text: input))

        switch command {
        case .addMusic(let title):
            queueMusicWorkerTask(songTitle: title, shouldPlayWhenReady: false)
        case .playMusic(let title):
            if !playExistingMusicTrack(matching: title) {
                queueMusicWorkerTask(songTitle: title, shouldPlayWhenReady: true)
            }
        }

        persist()
        return true
    }

    private func queueMusicWorkerTask(songTitle title: String, shouldPlayWhenReady: Bool) {
        let cleanTitle = normalizedTitle(title)
        guard !cleanTitle.isEmpty else {
            messages.append(ChatMessage(role: .assistant, text: "Tell me which song to add to Music."))
            return
        }

        refreshMusicLibraryFromDisk()
        if !shouldPlayWhenReady,
           let existing = musicTracks.first(where: { tracksMatch($0.title, cleanTitle) && !$0.filePath.isEmpty }) {
            messages.append(ChatMessage(role: .assistant, text: "\"\(existing.title)\" is already in Music."))
            return
        }

        ensureMiniAppDirectories()
        if shouldPlayWhenReady {
            pendingMusicPlaybackTitles.append(cleanTitle)
        }

        let prompt = musicWorkerPrompt(songTitle: cleanTitle, shouldPlayWhenReady: shouldPlayWhenReady)
        let title = shouldPlayWhenReady ? "Add and play \(cleanTitle) in Music" : "Add \(cleanTitle) to Music"
        enqueueTask(
            title: title,
            prompt: prompt,
            projectPath: musicLibraryPath,
            reason: "Music mini app workspace",
            worker: settings.taskWorker ?? settings.preferredWorker,
            model: defaultTaskModel(for: settings.taskWorker ?? settings.preferredWorker),
            provider: defaultTaskProvider(for: settings.taskWorker ?? settings.preferredWorker),
            rememberProject: false
        )
    }

    private func playExistingMusicTrack(matching query: String) -> Bool {
        let cleanQuery = normalizedTitle(query)
        guard !cleanQuery.isEmpty else {
            messages.append(ChatMessage(role: .assistant, text: "Tell me which song to play."))
            return true
        }

        if let existingIndex = musicTracks.firstIndex(where: { tracksMatch($0.title, cleanQuery) && !$0.filePath.isEmpty }) {
            let track = musicTracks[existingIndex]
            playMusicTrack(track)
            messages.append(ChatMessage(role: .assistant, text: "Playing \"\(track.title)\" in Music."))
            return true
        }

        refreshMusicLibraryFromDisk()
        if let refreshed = musicTracks.first(where: { tracksMatch($0.title, cleanQuery) && canOpenMusicTrack($0) }) {
            playMusicTrack(refreshed)
            if !refreshed.filePath.isEmpty {
                messages.append(ChatMessage(role: .assistant, text: "Playing \"\(refreshed.title)\" in Music."))
            }
            return true
        }

        return false
    }

    private func normalizedTitle(_ title: String) -> String {
        var clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        clean = clean.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))
        let fillerPhrases = [
            "and add it to music",
            "add it to music",
            "to music miniapps",
            "to music miniapp",
            "music miniapps",
            "music miniapp",
            "to mini apps",
            "to mini app",
            "to miniapps",
            "to miniapp",
            "tominiapps",
            "tominiapp",
            "mini apps",
            "mini app",
            "miniapps",
            "miniapp",
            "to music",
            "in music",
            "у музику",
            "в музику",
            "до музики"
        ]
        for phrase in fillerPhrases {
            clean = clean.replacingOccurrences(of: phrase, with: "", options: [.caseInsensitive])
        }
        return clean.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func tracksMatch(_ lhs: String, _ rhs: String) -> Bool {
        let first = lhs.lowercased()
        let second = rhs.lowercased()
        return first == second || first.contains(second) || second.contains(first)
    }

    private var miniAppsRootURL: URL {
        persistence.stateURL
            .deletingLastPathComponent()
            .appendingPathComponent("MiniApps", isDirectory: true)
    }

    private var musicLibraryURL: URL {
        miniAppsRootURL.appendingPathComponent("Music", isDirectory: true)
    }

    private var runtimeMiniAppsDirectoryURL: URL {
        miniAppsRootURL.appendingPathComponent("Runtime", isDirectory: true)
    }

    private var runtimeWebAppsDirectoryURL: URL {
        miniAppsRootURL.appendingPathComponent("Web", isDirectory: true)
    }

    func backendDataDirectory(for app: MiniAppDefinition) -> URL {
        runtimeMiniAppStateDirectoryURL.appendingPathComponent("Backends/" + (app.runtimeID ?? app.id.uuidString), isDirectory: true)
    }

    private var runtimeMiniAppStateDirectoryURL: URL {
        miniAppsRootURL.appendingPathComponent("RuntimeState", isDirectory: true)
    }

    private var musicSourcesURL: URL {
        musicLibraryURL.appendingPathComponent("sources.json")
    }

    private var imageMinifierOutputURL: URL {
        miniAppsRootURL.appendingPathComponent("ImageMinifier", isDirectory: true)
    }

    private var videoDownloadsURL: URL {
        miniAppsRootURL.appendingPathComponent("Videos", isDirectory: true)
    }

    private var clipboardDirectoryURL: URL {
        miniAppsRootURL.appendingPathComponent("Clipboard", isDirectory: true)
    }

    private var clipboardHistoryExportURL: URL {
        clipboardDirectoryURL.appendingPathComponent("history.json")
    }

    private var supportedAudioExtensions: Set<String> {
        ["aac", "aiff", "caf", "flac", "m4a", "mp3", "wav"]
    }

    private func ensureMiniAppDirectories() {
        do {
            try FileManager.default.createDirectory(at: musicLibraryURL, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: clipboardDirectoryURL, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: imageMinifierOutputURL, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: videoDownloadsURL, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: runtimeMiniAppsDirectoryURL, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: runtimeWebAppsDirectoryURL, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: runtimeMiniAppStateDirectoryURL, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: musicSourcesURL.path) {
                try Data("[]".utf8).write(to: musicSourcesURL, options: [.atomic])
            }
        } catch {
            NSLog("Failed to create Orc mini app directories: \(error.localizedDescription)")
        }
    }

    private func runtimeMiniAppStateURL(for runtimeID: String) -> URL {
        runtimeMiniAppStateDirectoryURL.appendingPathComponent("\(runtimeID).json")
    }

    private func startRuntimeMiniAppsWatcher() {
        stopRuntimeMiniAppsWatcher()
        ensureMiniAppDirectories()

        let descriptor = open(runtimeMiniAppsDirectoryURL.path, O_EVTONLY)
        guard descriptor >= 0 else {
            NSLog("Failed to watch Orc runtime mini app directory")
            return
        }

        runtimeMiniAppsWatcherDescriptor = descriptor
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .delete, .rename, .extend, .attrib, .link, .revoke],
            queue: DispatchQueue.global(qos: .utility)
        )

        source.setEventHandler { [weak self] in
            Task { @MainActor in
                self?.scheduleRuntimeMiniAppsReload()
            }
        }

        source.setCancelHandler { [descriptor] in
            close(descriptor)
        }

        runtimeMiniAppsWatcher = source
        source.resume()
    }

    private func stopRuntimeMiniAppsWatcher() {
        runtimeMiniAppsReloadWorkItem?.cancel()
        runtimeMiniAppsReloadWorkItem = nil
        runtimeMiniAppsWatcher?.cancel()
        runtimeMiniAppsWatcher = nil
        runtimeMiniAppsWatcherDescriptor = -1
    }

    private func scheduleRuntimeMiniAppsReload() {
        runtimeMiniAppsReloadWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.reloadRuntimeMiniApps(announceInChat: false)
            }
        }

        runtimeMiniAppsReloadWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: workItem)
    }

    private func runtimeMiniAppManifestPath(for miniApp: MiniAppDefinition) -> String? {
        guard let runtimeID = miniApp.runtimeID else { return nil }
        return runtimeMiniAppManifestFiles[runtimeID]
    }

    private func ensureRuntimeWebPermission(
        _ permission: RuntimeWebAppPermission,
        in manifest: RuntimeWebAppManifest
    ) throws {
        guard manifest.permissions.contains(permission) else {
            throw RuntimeWebBridgeError.permissionDenied(permission.rawValue)
        }
    }

    private func runtimeWebTaskPayload(_ task: PMTask) -> [String: Any] {
        [
            "id": task.id.uuidString,
            "title": task.title,
            "status": task.status.rawValue,
            "worker": task.worker.rawValue,
            "model": task.model,
            "provider": task.provider,
            "projectPath": task.projectPath,
            "resultSummary": task.resultSummary,
            "errorMessage": task.errorMessage as Any,
            "updatedAt": ISO8601DateFormatter().string(from: task.updatedAt),
            "createdAt": ISO8601DateFormatter().string(from: task.createdAt)
        ]
    }

    private func runtimeWebMessagePayload(_ message: ChatMessage) -> [String: Any] {
        [
            "id": message.id.uuidString,
            "role": message.role.rawValue,
            "text": message.text,
            "createdAt": ISO8601DateFormatter().string(from: message.createdAt),
            "taskID": message.taskID?.uuidString as Any
        ]
    }

    private func runtimeWebSuccessPayload(
        status: String = "success",
        message: String,
        extra: [String: Any] = [:]
    ) -> [String: Any] {
        var payload: [String: Any] = [
            "ok": true,
            "status": status,
            "message": message
        ]
        for (key, value) in extra {
            payload[key] = value
        }
        return payload
    }

    private func runtimeTerminalSessionSummaryPayload(_ snapshot: RuntimeTerminalSessionSnapshot) -> [String: Any] {
        [
            "id": snapshot.id.uuidString,
            "runtimeAppID": snapshot.runtimeAppID,
            "command": snapshot.command,
            "workingDirectory": snapshot.workingDirectory as Any,
            "status": runtimeTerminalSessionStatus(for: snapshot),
            "processID": snapshot.processID as Any,
            "exitCode": snapshot.exitCode as Any,
            "errorMessage": snapshot.errorMessage as Any,
            "createdAt": ISO8601DateFormatter().string(from: snapshot.createdAt),
            "updatedAt": ISO8601DateFormatter().string(from: snapshot.updatedAt),
            "outputLength": snapshot.output.count
        ]
    }

    private func runtimeTerminalSessionReadPayload(
        _ snapshot: RuntimeTerminalSessionSnapshot,
        offset: Int
    ) -> [String: Any] {
        let safeOffset = max(0, min(offset, snapshot.output.count))
        var payload = runtimeTerminalSessionSummaryPayload(snapshot)
        payload["output"] = stringSlice(snapshot.output, fromCharacterOffset: safeOffset)
        payload["nextOffset"] = snapshot.output.count
        return payload
    }

    private func runtimeTerminalSessionStatus(for snapshot: RuntimeTerminalSessionSnapshot) -> String {
        if snapshot.isRunning {
            return "running"
        }
        if snapshot.errorMessage != nil {
            return "failed"
        }
        return "completed"
    }

    private func stringSlice(_ text: String, fromCharacterOffset offset: Int) -> String {
        guard offset > 0 else { return text }
        let index = text.index(text.startIndex, offsetBy: offset, limitedBy: text.endIndex) ?? text.endIndex
        return String(text[index...])
    }

    private func runtimeWebAppStableID(for miniApp: MiniAppDefinition) -> String {
        miniApp.runtimeWebManifest?.id ?? miniApp.runtimeID ?? miniApp.id.uuidString
    }

    private func runtimeWebWorkingDirectory(
        from params: [String: Any],
        miniApp: MiniAppDefinition
    ) throws -> String? {
        let requestedValue = (params["workingDirectory"] as? String)
            ?? (params["projectPath"] as? String)
            ?? {
                let value = miniApp.projectPath.trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? settings.selectedProjectPath : value
            }()
            ?? ""
        let requested = requestedValue.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !requested.isEmpty else { return nil }

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: requested, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw RuntimeWebBridgeError.invalidParameters("Working directory not found")
        }
        return requested
    }

    private func startRuntimeTerminalSession(
        command: String,
        workingDirectory: String?,
        miniApp: MiniAppDefinition
    ) -> RuntimeTerminalSessionSnapshot {
        let sessionID = UUID()
        let appID = runtimeWebAppStableID(for: miniApp)
        let now = Date()
        let initialSnapshot = RuntimeTerminalSessionSnapshot(
            id: sessionID,
            runtimeAppID: appID,
            command: command,
            workingDirectory: workingDirectory,
            createdAt: now,
            updatedAt: now,
            processID: nil,
            isRunning: true,
            exitCode: nil,
            output: "",
            errorMessage: nil
        )
        terminalSessionSnapshots[sessionID] = initialSnapshot

        let runner = TerminalSessionRunner(id: sessionID) { [weak self] event in
            self?.handle(event, terminalSessionID: sessionID)
        }
        terminalSessions[sessionID] = runner
        runner.start(command: command, workingDirectory: workingDirectory)
        return terminalSessionSnapshots[sessionID] ?? initialSnapshot
    }

    private func handle(_ event: TerminalSessionEvent, terminalSessionID: UUID) {
        guard var snapshot = terminalSessionSnapshots[terminalSessionID] else { return }

        switch event {
        case .started(let processID):
            snapshot.processID = processID
            snapshot.isRunning = true
            snapshot.updatedAt = Date()
        case .output(let text):
            snapshot.output += text
            snapshot.updatedAt = Date()
        case .completed(let exitCode):
            snapshot.isRunning = false
            snapshot.exitCode = exitCode
            snapshot.updatedAt = Date()
            terminalSessions[terminalSessionID] = nil
        case .failed(let message):
            snapshot.isRunning = false
            snapshot.errorMessage = message
            snapshot.updatedAt = Date()
            terminalSessions[terminalSessionID] = nil
        }

        terminalSessionSnapshots[terminalSessionID] = snapshot
    }

    private func runtimeTerminalSession(
        id: UUID,
        miniApp: MiniAppDefinition
    ) throws -> RuntimeTerminalSessionSnapshot {
        guard let snapshot = terminalSessionSnapshots[id] else {
            throw RuntimeWebBridgeError.invalidParameters("Terminal session not found")
        }
        guard snapshot.runtimeAppID == runtimeWebAppStableID(for: miniApp) else {
            throw RuntimeWebBridgeError.permissionDenied("terminal")
        }
        return snapshot
    }

    private func runtimeMiniAppsWorkerContract(for miniApp: MiniAppDefinition? = nil) -> String {
        let specificPath = miniApp.flatMap(runtimeMiniAppManifestPath(for:))
        let specificID = miniApp?.runtimeID ?? "<runtime-app-id>"
        return """
        Runtime mini app contract
        - Dynamic apps root lives in: \(runtimeMiniAppsPath)
        - Declarative manifests live in: \(runtimeMiniAppsDirectoryURL.path)
        - Web runtime app folders live in: \(runtimeWebAppsDirectoryURL.path)
        - Orc auto-reloads valid manifest changes from that folder without rebuild/relaunch.
        - To update an existing runtime app, edit its existing JSON file in place instead of creating a duplicate id.
        - Existing app id: \(specificID)
        - Existing manifest path: \(specificPath ?? "Create or update a .json file inside the runtime folder.")
        - Use JSON with schemaVersion=1.
        - Supported block types: stack, group, divider, text, input, textarea, button.
        - Supported action types: submitTask, copyToClipboard, openURL, openApp, revealPath.
        - Keep ids stable. Do not reuse a built-in app id.
        - If the app only needs forms/buttons/simple state, prefer runtime manifest editing over native Swift changes.
        - Use native Swift mini apps only when the runtime schema is clearly insufficient.
        """
    }

    private func runtimeWebAppsWorkerContract() -> String {
        """
        Runtime web app contract
        - Web runtime app folders live in: \(runtimeWebAppsDirectoryURL.path)
        - Each app is a folder with manifest.json plus index.html/main.js/styles.css/assets as needed.
        - Orc hosts the app inside WKWebView.
        - First bridge methods available from JS are: createTask, listTasks, getTask, appendTask, copyToClipboard, openURL, reloadApps, runTerminalCommand, startTerminalSession, listTerminalSessions, readTerminalSession, sendTerminalInput, stopTerminalSession.
        - Permissions must be declared in manifest.json under permissions, including terminal for shell access.
        - Prefer web runtime for rich UI, preview, canvas, streaming, or complex interactions.
        - Prefer declarative runtime only for simple forms and small utility tools.
        """
    }

    private func renderRuntimeTemplate(
        _ template: String,
        values: [String: String],
        miniApp: MiniAppDefinition
    ) -> String {
        var rendered = template
        for (key, value) in values {
            rendered = rendered.replacingOccurrences(of: "{{\(key)}}", with: value)
        }
        rendered = rendered.replacingOccurrences(of: "{{appName}}", with: miniApp.name)
        return rendered
    }

    private func runtimeJSONDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func runtimeJSONEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private func runtimeMiniAppsSummary(declarativeAppsCount: Int, webAppsCount: Int, issuesCount: Int) -> String {
        let total = declarativeAppsCount + webAppsCount
        let summary = "Reloaded \(total) dynamic app\(total == 1 ? "" : "s") (\(declarativeAppsCount) declarative, \(webAppsCount) web)."
        if issuesCount > 0 {
            return "\(summary) Found \(issuesCount) issue\(issuesCount == 1 ? "" : "s")."
        }
        return summary
    }

    private func runtimeManifestHasRenderableContent(_ blocks: [RuntimeMiniAppBlock]) -> Bool {
        for block in blocks {
            switch block.type {
            case .stack, .group:
                if runtimeManifestHasRenderableContent(block.blocks) {
                    return true
                }
            case .divider:
                continue
            case .text, .input, .textarea, .button:
                return true
            }
        }
        return false
    }

    private func ensureStarterRuntimeMiniApps() {
        ensureMiniAppDirectories()
        let starterFiles: [(String, String)] = [
            ("scratchpad.json", Self.starterScratchpadManifest),
            ("quick-task.json", Self.starterQuickTaskManifest)
        ]

        for (fileName, content) in starterFiles {
            let url = runtimeMiniAppsDirectoryURL.appendingPathComponent(fileName)
            guard !FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                try Data(content.utf8).write(to: url, options: [.atomic])
            } catch {
                NSLog("Failed to write starter runtime mini app \(fileName): \(error.localizedDescription)")
            }
        }
    }

    private func ensureStarterRuntimeWebApps() {
        ensureMiniAppDirectories()
        do {
            let starters: [(folder: String, files: [(String, String)])] = [
                (
                    "bridge-demo-web-runtime",
                    [
                        ("manifest.json", Self.starterRuntimeWebManifest),
                        ("index.html", Self.starterRuntimeWebHTML),
                        ("styles.css", Self.starterRuntimeWebCSS),
                        ("main.js", Self.starterRuntimeWebJS)
                    ]
                ),
                (
                    "bridge-console-web-runtime",
                    [
                        ("manifest.json", Self.starterRuntimeWebConsoleManifest),
                        ("index.html", Self.starterRuntimeWebConsoleHTML),
                        ("styles.css", Self.starterRuntimeWebCSS),
                        ("main.js", Self.starterRuntimeWebConsoleJS)
                    ]
                ),
                (
                    "bridge-terminal-web-runtime",
                    [
                        ("manifest.json", Self.starterRuntimeWebTerminalManifest),
                        ("index.html", Self.starterRuntimeWebTerminalHTML),
                        ("styles.css", Self.starterRuntimeWebCSS),
                        ("main.js", Self.starterRuntimeWebTerminalJS)
                    ]
                )
            ]

            for starter in starters {
                let folderURL = runtimeWebAppsDirectoryURL.appendingPathComponent(starter.folder, isDirectory: true)
                try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

                for (name, content) in starter.files {
                    let fileURL = folderURL.appendingPathComponent(name)
                    guard !FileManager.default.fileExists(atPath: fileURL.path) else { continue }
                    try Data(content.utf8).write(to: fileURL, options: [.atomic])
                }
            }
        } catch {
            NSLog("Failed to write starter runtime web app: \(error.localizedDescription)")
        }
    }

    private func runtimeFolderVersionToken(at folderURL: URL) -> String {
        guard let enumerator = FileManager.default.enumerator(
            at: folderURL,
            includingPropertiesForKeys: [URLResourceKey.contentModificationDateKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return UUID().uuidString
        }

        var latestDate = Date.distantPast
        for case let fileURL as URL in enumerator {
                if let values = try? fileURL.resourceValues(forKeys: [URLResourceKey.contentModificationDateKey]),
                    let modified = values.contentModificationDate,
               modified > latestDate {
                latestDate = modified
            }
        }

          if let values = try? folderURL.resourceValues(forKeys: [URLResourceKey.contentModificationDateKey]),
              let rootModified = values.contentModificationDate,
           rootModified > latestDate {
            latestDate = rootModified
        }

        return latestDate == .distantPast ? UUID().uuidString : ISO8601DateFormatter().string(from: latestDate)
    }

    private func refreshMusicLibraryFromDisk() {
        ensureMiniAppDirectories()
        guard let enumerator = FileManager.default.enumerator(
            at: musicLibraryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return
        }

        var discovered: [URL] = []
        for case let url as URL in enumerator {
            if supportedAudioExtensions.contains(url.pathExtension.lowercased()) {
                discovered.append(url)
            }
        }

        var changed = false
        let discoveredPaths = Set(discovered.map(\.path))
        let sourceRecords = loadMusicSourceRecords()
        let sourceURLs = Set(sourceRecords.map(\.url))
        musicTracks.removeAll { track in
            guard track.filePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return false
            }
            guard track.sourceURL == nil || !sourceURLs.contains(track.sourceURL ?? "") else {
                return false
            }
            changed = true
            return true
        }
        musicTracks.removeAll { track in
            guard isInMusicLibrary(track.filePath), !discoveredPaths.contains(track.filePath) else {
                return false
            }
            changed = true
            return true
        }

        let existingPaths = Set(musicTracks.map(\.filePath))
        for url in discovered.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where !existingPaths.contains(url.path) {
            musicTracks.append(MusicTrack(
                title: url.deletingPathExtension().lastPathComponent,
                filePath: url.path
            ))
            changed = true
        }

        let existingSourceURLs = Set(musicTracks.compactMap(\.sourceURL))
        for record in sourceRecords where !existingSourceURLs.contains(record.url) {
            musicTracks.append(MusicTrack(
                id: record.id,
                title: record.title,
                artist: record.artist,
                sourceURL: record.url,
                sourceKind: record.kind,
                addedAt: record.addedAt
            ))
            changed = true
        }

        if changed {
            persist()
        }
    }

    private func loadMusicSourceRecords() -> [MusicSourceRecord] {
        ensureMiniAppDirectories()
        guard FileManager.default.fileExists(atPath: musicSourcesURL.path) else {
            return []
        }

        do {
            let data = try Data(contentsOf: musicSourcesURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode([MusicSourceRecord].self, from: data)
        } catch {
            NSLog("Failed to read Orc music sources: \(error.localizedDescription)")
            return []
        }
    }

    private func saveMusicSourceRecords(_ records: [MusicSourceRecord]) {
        ensureMiniAppDirectories()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(records)
            try data.write(to: musicSourcesURL, options: [.atomic])
        } catch {
            messages.append(ChatMessage(
                role: .system,
                text: "Could not update Music sources: \(error.localizedDescription)"
            ))
        }
    }

    private func copyAudioFileIntoMusicLibrary(_ sourceURL: URL) -> URL? {
        ensureMiniAppDirectories()
        guard supportedAudioExtensions.contains(sourceURL.pathExtension.lowercased()) else {
            return nil
        }

        let destination = uniqueDestinationURL(for: sourceURL.lastPathComponent, in: musicLibraryURL)
        do {
            if sourceURL.path != destination.path {
                try FileManager.default.copyItem(at: sourceURL, to: destination)
            }
            return destination
        } catch {
            messages.append(ChatMessage(
                role: .system,
                text: "Could not add \(sourceURL.lastPathComponent) to Music: \(error.localizedDescription)"
            ))
            return nil
        }
    }

    private func uniqueDestinationURL(for filename: String, in directory: URL) -> URL {
        let baseURL = directory.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: baseURL.path) else {
            return baseURL
        }

        let name = baseURL.deletingPathExtension().lastPathComponent
        let ext = baseURL.pathExtension
        var counter = 2
        while true {
            let candidateName = ext.isEmpty ? "\(name) \(counter)" : "\(name) \(counter).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            counter += 1
        }
    }

    private func isInMusicLibrary(_ path: String) -> Bool {
        path.hasPrefix(musicLibraryURL.path + "/")
    }

    private func canOpenMusicTrack(_ track: MusicTrack) -> Bool {
        !track.filePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(track.sourceURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func playMusicSource(_ track: MusicTrack) {
        guard let source = track.sourceURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: source),
              !source.isEmpty else {
            currentMusicTrackID = track.id
            isMusicPlaying = false
            messages.append(ChatMessage(
                role: .assistant,
                text: "\"\(track.title)\" is in Music, but it does not have a local audio file or source link yet."
            ))
            persist()
            return
        }

        openMusicSource(url, for: track)
        currentMusicTrackID = track.id
        isMusicPlaying = false
        persist()
    }

    private func openMusicSource(_ url: URL, for track: MusicTrack) {
        let service = MusicServiceKind(rawValue: track.sourceKind ?? "")
        switch service {
        case .spotify:
            openSourceURL(url, appBundleID: "com.spotify.client", appName: "Spotify", title: track.title)
        case .appleMusic:
            openSourceURL(url, appBundleID: "com.apple.Music", appName: "Music", title: track.title)
        case .youtubeMusic:
            messages.append(ChatMessage(
                role: .assistant,
                text: "YouTube Music has no native macOS app integration here. Use Spotify or Apple Music for non-browser playback."
            ))
        case .none:
            messages.append(ChatMessage(
                role: .assistant,
                text: "\"\(track.title)\" has an unknown music source. Add it again with Spotify or Apple Music."
            ))
        }
    }

    private func openSourceURL(_ url: URL, appBundleID: String, appName: String, title: String) {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appBundleID) else {
            messages.append(ChatMessage(
                role: .assistant,
                text: "\(appName) is not installed, so I did not open \"\(title)\" in a browser."
            ))
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration) { [weak self] _, error in
            guard let self else { return }
            Task { @MainActor in
                if let error {
                    self.messages.append(ChatMessage(
                        role: .assistant,
                        text: "Could not open \"\(title)\" in \(appName): \(error.localizedDescription)"
                    ))
                } else {
                    self.messages.append(ChatMessage(role: .assistant, text: "Opened \"\(title)\" in \(appName)."))
                }
                self.persist()
            }
        }
    }

    private func musicSearchURL(for title: String, service: MusicServiceKind) -> String {
        switch service {
        case .spotify:
            return "spotify:search:\(spotifyQuery(for: title))"
        case .appleMusic:
            return "https://music.apple.com/search?term=\(youtubeMusicQuery(for: title))"
        case .youtubeMusic:
            return "https://music.youtube.com/search?q=\(youtubeMusicQuery(for: title))"
        }
    }

    private func exportClipboardHistoryForWorkers() {
        ensureMiniAppDirectories()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(clipboardHistory)
            try data.write(to: clipboardHistoryExportURL, options: [.atomic])
        } catch {
            NSLog("Failed to export Orc clipboard history: \(error.localizedDescription)")
        }
    }

    private func musicWorkerPrompt(songTitle: String, shouldPlayWhenReady: Bool) -> String {
        """
        You are working for Orc's Music mini app. Do not edit Orc state.json and do not create placeholder rows.

        User request:
        \(shouldPlayWhenReady ? "Add and prepare to play" : "Add") "\(songTitle)" in the Music mini app.

        Music mini app contract:
        - The app scans this folder for playable audio:
          \(musicLibraryPath)
        - Put the real audio file there. Supported extensions: \(supportedAudioExtensions.sorted().joined(separator: ", ")).
        - The filename becomes the title in Orc. Prefer "Artist - Title.ext" if you know the artist.
        - If a real local audio file is unavailable, add or update this JSON file instead:
          \(musicSourcesPath)
        - Preferred source integrations are Spotify and Apple Music because they open native macOS apps.
        - JSON format:
          [
            {
              "id": "\(UUID())",
              "title": "\(songTitle)",
              "artist": "",
              "url": "spotify:search:\(spotifyQuery(for: songTitle))",
              "kind": "spotify",
              "addedAt": "\(ISO8601DateFormatter().string(from: Date()))"
            }
          ]
        - If the user asks for Apple Music, use music://music.apple.com/search?term=\(youtubeMusicQuery(for: songTitle)) and kind appleMusic.
        - Use YouTube Music only when the user explicitly asks for it or no native app service is acceptable.
        - If no exact URL is available, a service search URL is acceptable; do not claim it is an exact playable file.
        - If the file already exists there, report that instead of duplicating it.
        - If you need to download or access the network, ask for approval through the normal CLI approval flow.
        - If you cannot legally/source a real playable audio file, ask the user to provide the audio file. Do not fake success.

        Completion:
        - Reply with the final file path you created or reused.
        - If blocked, ask one clear question.
        """
    }

    private func playPendingMusicIfAvailable() {
        guard !pendingMusicPlaybackTitles.isEmpty else { return }
        for title in pendingMusicPlaybackTitles {
            if let track = musicTracks.first(where: { tracksMatch($0.title, title) && canOpenMusicTrack($0) }) {
                playMusicTrack(track)
                pendingMusicPlaybackTitles.removeAll { $0 == title }
                persist()
                return
            }
        }
    }

    private func youtubeMusicQuery(for title: String) -> String {
        title.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? title
    }

    private func spotifyQuery(for title: String) -> String {
        title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
    }

    private func isSupportedYouTubeURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else {
            return false
        }
        return host == "youtu.be"
            || host == "youtube.com"
            || host.hasSuffix(".youtube.com")
            || host == "music.youtube.com"
    }

    private func executablePath(candidates: [String]) -> String? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func downloadEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let extraPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let existingPath = environment["PATH"], !existingPath.isEmpty {
            environment["PATH"] = "\(extraPath):\(existingPath)"
        } else {
            environment["PATH"] = extraPath
        }
        return environment
    }

    private func runWindowScript(app: ActiveAppSnapshot, windowTitle: String, close: Bool) {
        let processName = appleScriptEscaped(app.name)
        let title = appleScriptEscaped(windowTitle)
        let action = close ? "click button 1 of targetWindow" : "perform action \"AXRaise\" of targetWindow"
        let script = """
        tell application "System Events"
            if exists process "\(processName)" then
                tell process "\(processName)"
                    if "\(title)" is not "" and exists window "\(title)" then
                        set targetWindow to window "\(title)"
                    else if (count of windows) > 0 then
                        set targetWindow to window 1
                    else
                        return
                    end if
                    \(action)
                end tell
            end if
        end tell
        """
        NSAppleScript(source: script)?.executeAndReturnError(nil)
    }

    private func appleScriptEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func taskTitle(from input: String) -> String {
        let firstLine = input
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "New task"
        let cleaned = firstLine
            .replacingOccurrences(of: #"^(please|pls|can you|could you|make me|create|build|add)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "New task" }
        if cleaned.count <= 60 { return cleaned }
        let end = cleaned.index(cleaned.startIndex, offsetBy: 57)
        return String(cleaned[..<end]) + "..."
    }

    private func directTaskPrompt(from input: String) -> String {
        let memoryContext = ChatReplySession.memorySummary(for: input, memory: orchestratorMemory)
        return """
        You are a worker agent managed by Orc, a local PM app.

        Direct task from user:
        \(input)

        Relevant Orc memory:
        \(memoryContext)

        Operating rules:
        - Work only inside the selected project folder unless the user explicitly approves more access.
        - Ask a clear question if you are blocked or need a product decision.
        - Report concise progress and a final result summary.
        - Do not claim completion until the requested work is actually handled.
        """
    }

        private static func runtimeMiniAppUUID(for runtimeID: String) -> UUID {
                let digest = Array(SHA256.hash(data: Data("orc-runtime-mini-app:\(runtimeID)".utf8)).prefix(16))
                let bytes: [UInt8] = [
                        digest[0], digest[1], digest[2], digest[3],
                        digest[4], digest[5],
                        (digest[6] & 0x0F) | 0x40,
                        digest[7],
                        (digest[8] & 0x3F) | 0x80,
                        digest[9],
                        digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]
                ]

                return UUID(uuid: (
                        bytes[0], bytes[1], bytes[2], bytes[3],
                        bytes[4], bytes[5], bytes[6], bytes[7],
                        bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
                ))
        }

        private static let starterScratchpadManifest = #"""
        {
            "schemaVersion": 1,
            "id": "scratchpad-runtime",
            "kind": "runtime",
            "name": "Scratchpad",
            "details": "Quick local notes without rebuilding Orc.",
            "icon": "note.text",
            "blocks": [
                {
                    "id": "main",
                    "type": "group",
                    "title": "Scratchpad",
                    "blocks": [
                        {
                            "id": "intro",
                            "type": "text",
                            "text": "This runtime mini app hot-reloads from App Support. Edit the JSON and save."
                        },
                        {
                            "id": "divider-1",
                            "type": "divider"
                        },
                        {
                            "id": "notes",
                            "type": "textarea",
                            "title": "Notes",
                            "placeholder": "Write anything here...",
                            "key": "notes"
                        },
                        {
                            "id": "actions",
                            "type": "stack",
                            "layout": "horizontal",
                            "blocks": [
                                {
                                    "id": "copy",
                                    "type": "button",
                                    "title": "Copy Notes",
                                    "action": {
                                        "type": "copyToClipboard",
                                        "template": "{{notes}}"
                                    }
                                }
                            ]
                        }
                    ]
                }
            ]
        }
        """#

        private static let starterQuickTaskManifest = #"""
        {
            "schemaVersion": 1,
            "id": "quick-task-runtime",
            "kind": "runtime",
            "name": "Quick Task",
            "details": "Compose a task prompt and send it to the selected worker without writing Swift code.",
            "icon": "bolt.badge.clock",
            "blocks": [
                {
                    "id": "main",
                    "type": "group",
                    "title": "Task Form",
                    "blocks": [
                        {
                            "id": "intro",
                            "type": "text",
                            "text": "Fill the fields and create a new Orc task from this runtime manifest."
                        },
                        {
                            "id": "divider-1",
                            "type": "divider"
                        },
                        {
                            "id": "goal",
                            "type": "input",
                            "title": "Goal",
                            "placeholder": "What should Orc do?",
                            "key": "goal"
                        },
                        {
                            "id": "details",
                            "type": "textarea",
                            "title": "Details",
                            "placeholder": "Extra instructions, acceptance criteria, links...",
                            "key": "details"
                        },
                        {
                            "id": "actions",
                            "type": "stack",
                            "layout": "horizontal",
                            "blocks": [
                                {
                                    "id": "submit",
                                    "type": "button",
                                    "title": "Create Task",
                                    "action": {
                                        "type": "submitTask",
                                        "template": "Goal: {{goal}}\n\nDetails:\n{{details}}"
                                    }
                                },
                                {
                                    "id": "copy",
                                    "type": "button",
                                    "title": "Copy Prompt",
                                    "action": {
                                        "type": "copyToClipboard",
                                        "template": "Goal: {{goal}}\n\nDetails:\n{{details}}"
                                    }
                                }
                            ]
                        }
                    }
                }
            ]
        }
        """#

                private static let starterRuntimeWebManifest = #"""
                {
                        "schemaVersion": 1,
                    "id": "bridge-demo-web-runtime",
                        "kind": "runtimeWeb",
                    "name": "Bridge Demo",
                    "details": "Starter runtime web app hosted inside Orc with a live JS bridge.",
                        "icon": "globe",
                        "entry": "index.html",
                    "permissions": ["tasks", "clipboard", "openURL", "reloadApps"]
                }
                """#

                private static let starterRuntimeWebHTML = #"""
                <!doctype html>
                <html lang="en">
                <head>
                    <meta charset="utf-8" />
                    <meta name="viewport" content="width=device-width, initial-scale=1" />
                      <title>Bridge Demo Runtime</title>
                    <link rel="stylesheet" href="styles.css" />
                </head>
                <body>
                    <main class="app-shell">
                        <p class="eyebrow">Orc runtime web app</p>
                        <h1>Bridge Demo</h1>
                        <p>Edit these files in App Support and use the Orc bridge without rebuilding Orc.</p>
                        <div class="actions">
                            <button id="task">Create demo task</button>
                            <button id="list">List tasks</button>
                            <button id="append">Append to latest</button>
                            <button id="copy">Copy message</button>
                              <button id="open">Open GitHub</button>
                            <button id="refresh">Reload page</button>
                        </div>
                        <pre id="info"></pre>
                    </main>
                    <script src="main.js"></script>
                </body>
                </html>
                """#

                private static let starterRuntimeWebCSS = #"""
                :root {
                    color-scheme: dark;
                    font-family: Inter, system-ui, sans-serif;
                }

                body {
                    margin: 0;
                    padding: 24px;
                    background: #111315;
                    color: #f3f5f7;
                }

                .app-shell {
                    max-width: 720px;
                    padding: 24px;
                    border: 1px solid rgba(255,255,255,0.08);
                    border-radius: 18px;
                    background: linear-gradient(180deg, rgba(255,255,255,0.03), rgba(255,255,255,0.01));
                }

                .eyebrow {
                    text-transform: uppercase;
                    letter-spacing: 0.12em;
                    color: #7ea6ff;
                    font-size: 12px;
                }

                button {
                    margin-top: 12px;
                    border: 0;
                    border-radius: 10px;
                    padding: 10px 14px;
                    background: #2d6cff;
                    color: white;
                    font: inherit;
                    cursor: pointer;
                }

                .actions {
                    display: flex;
                    gap: 10px;
                    flex-wrap: wrap;
                }

                pre {
                    margin-top: 16px;
                    padding: 12px;
                    border-radius: 12px;
                    background: rgba(255,255,255,0.05);
                    color: #cfd6dd;
                    white-space: pre-wrap;
                }
                """#

                private static let starterRuntimeWebJS = #"""
                const info = document.getElementById('info');
                const refresh = document.getElementById('refresh');
                const task = document.getElementById('task');
                const list = document.getElementById('list');
                const append = document.getElementById('append');
                const copy = document.getElementById('copy');
                const open = document.getElementById('open');

                const payload = {
                    userAgent: navigator.userAgent,
                    bridge: typeof window.orc !== 'undefined' ? Object.keys(window.orc) : [],
                    permissions: window.orc?.environment?.permissions ?? [],
                    loadedAt: new Date().toISOString()
                };

                info.textContent = JSON.stringify(payload, null, 2);

                refresh?.addEventListener('click', () => {
                    window.location.reload();
                });

                task?.addEventListener('click', async () => {
                    try {
                        await window.orc.createTask({
                            prompt: 'Create a tiny demo task from the runtime web bridge.'
                        });
                        info.textContent = 'Demo task created via Orc bridge.';
                    } catch (error) {
                        info.textContent = String(error);
                    }
                });

                list?.addEventListener('click', async () => {
                    try {
                        const result = await window.orc.listTasks({ limit: 5 });
                        info.textContent = JSON.stringify(result, null, 2);
                    } catch (error) {
                        info.textContent = String(error);
                    }
                });

                append?.addEventListener('click', async () => {
                    try {
                        const result = await window.orc.listTasks({ limit: 1 });
                        const latest = result.tasks?.[0];
                        if (!latest) {
                            info.textContent = 'No tasks available to append to.';
                            return;
                        }
                        await window.orc.appendTask({
                            taskID: latest.id,
                            text: 'Follow-up from Bridge Demo web app.'
                        });
                        const updated = await window.orc.getTask({ taskID: latest.id });
                        info.textContent = JSON.stringify(updated, null, 2);
                    } catch (error) {
                        info.textContent = String(error);
                    }
                });

                copy?.addEventListener('click', async () => {
                    try {
                        await window.orc.copyToClipboard({
                            text: 'Copied from Hello Web runtime app.'
                        });
                        info.textContent = 'Copied text via Orc bridge.';
                    } catch (error) {
                        info.textContent = String(error);
                    }
                });

                open?.addEventListener('click', async () => {
                    try {
                        await window.orc.openURL({
                            url: 'https://github.com/'
                        });
                        info.textContent = 'Opened URL via Orc bridge.';
                    } catch (error) {
                        info.textContent = String(error);
                    }
                });
                """#

                private static let starterRuntimeWebConsoleManifest = #"""
                {
                        "schemaVersion": 1,
                        "id": "bridge-console-web-runtime",
                        "kind": "runtimeWeb",
                        "name": "Bridge Console",
                        "details": "Starter runtime web app with task bridge controls.",
                        "icon": "terminal",
                        "entry": "index.html",
                    "permissions": ["tasks", "clipboard", "openURL", "reloadApps", "terminal"]
                }
                """#

                private static let starterRuntimeWebConsoleHTML = #"""
                <!doctype html>
                <html lang="en">
                <head>
                    <meta charset="utf-8" />
                    <meta name="viewport" content="width=device-width, initial-scale=1" />
                    <title>Bridge Console</title>
                    <link rel="stylesheet" href="styles.css" />
                </head>
                <body>
                    <main class="app-shell">
                        <p class="eyebrow">Orc runtime web app</p>
                        <h1>Bridge Console</h1>
                        <p>Use the first Orc task bridge methods directly from a runtime web app.</p>
                        <div class="actions">
                            <button id="task">Create demo task</button>
                            <button id="list">List tasks</button>
                            <button id="append">Append to latest</button>
                            <button id="copy">Copy message</button>
                            <button id="open">Open GitHub</button>
                            <button id="refresh">Reload page</button>
                        </div>
                        <pre id="info"></pre>
                    </main>
                    <script src="main.js"></script>
                </body>
                </html>
                """#

                private static let starterRuntimeWebConsoleJS = #"""
                const info = document.getElementById('info');
                const refresh = document.getElementById('refresh');
                const task = document.getElementById('task');
                const list = document.getElementById('list');
                const append = document.getElementById('append');
                const copy = document.getElementById('copy');
                const open = document.getElementById('open');

                const payload = {
                    userAgent: navigator.userAgent,
                    bridge: typeof window.orc !== 'undefined' ? Object.keys(window.orc) : [],
                    permissions: window.orc?.environment?.permissions ?? [],
                    loadedAt: new Date().toISOString()
                };

                info.textContent = JSON.stringify(payload, null, 2);

                refresh?.addEventListener('click', () => {
                    window.location.reload();
                });

                task?.addEventListener('click', async () => {
                    try {
                        await window.orc.createTask({
                            prompt: 'Create a tiny demo task from the runtime web bridge.'
                        });
                        info.textContent = 'Demo task created via Orc bridge.';
                    } catch (error) {
                        info.textContent = String(error);
                    }
                });

                list?.addEventListener('click', async () => {
                    try {
                        const result = await window.orc.listTasks({ limit: 5 });
                        info.textContent = JSON.stringify(result, null, 2);
                    } catch (error) {
                        info.textContent = String(error);
                    }
                });

                append?.addEventListener('click', async () => {
                    try {
                        const result = await window.orc.listTasks({ limit: 1 });
                        const latest = result.tasks?.[0];
                        if (!latest) {
                            info.textContent = 'No tasks available to append to.';
                            return;
                        }
                        await window.orc.appendTask({
                            taskID: latest.id,
                            text: 'Follow-up from Bridge Console web app.'
                        });
                        const updated = await window.orc.getTask({ taskID: latest.id });
                        info.textContent = JSON.stringify(updated, null, 2);
                    } catch (error) {
                        info.textContent = String(error);
                    }
                });

                copy?.addEventListener('click', async () => {
                    try {
                        await window.orc.copyToClipboard({
                            text: 'Copied from Bridge Console runtime app.'
                        });
                        info.textContent = 'Copied text via Orc bridge.';
                    } catch (error) {
                        info.textContent = String(error);
                    }
                });

                open?.addEventListener('click', async () => {
                    try {
                        await window.orc.openURL({
                            url: 'https://github.com/'
                        });
                        info.textContent = 'Opened URL via Orc bridge.';
                    } catch (error) {
                        info.textContent = String(error);
                    }
                });
                """#

                private static let starterRuntimeWebTerminalManifest = #"""
                {
                        "schemaVersion": 1,
                        "id": "bridge-terminal-web-runtime",
                        "kind": "runtimeWeb",
                        "name": "Terminal Bridge",
                        "details": "Starter runtime web app for permissioned Orc terminal sessions.",
                        "icon": "terminal.fill",
                        "entry": "index.html",
                        "permissions": ["terminal", "reloadApps"]
                }
                """#

                private static let starterRuntimeWebTerminalHTML = #"""
                <!doctype html>
                <html lang="en">
                <head>
                    <meta charset="utf-8" />
                    <meta name="viewport" content="width=device-width, initial-scale=1" />
                    <title>Terminal Bridge</title>
                    <link rel="stylesheet" href="styles.css" />
                </head>
                <body>
                    <main class="app-shell">
                        <p class="eyebrow">Orc runtime web app</p>
                        <h1>Terminal Bridge</h1>
                        <p>Start a terminal session through Orc, then poll output without leaving the app shell.</p>
                        <div class="actions">
                            <button id="pwd">Run pwd</button>
                            <button id="list">Run ls</button>
                            <button id="sleep">Run sleep 20</button>
                            <button id="poll">Poll output</button>
                            <button id="stop">Stop session</button>
                        </div>
                        <pre id="info"></pre>
                    </main>
                    <script src="main.js"></script>
                </body>
                </html>
                """#

                private static let starterRuntimeWebTerminalJS = #"""
                const info = document.getElementById('info');
                const pwd = document.getElementById('pwd');
                const list = document.getElementById('list');
                const sleep = document.getElementById('sleep');
                const poll = document.getElementById('poll');
                const stop = document.getElementById('stop');

                let activeSessionID = null;
                let offset = 0;

                function render(value) {
                    info.textContent = typeof value === 'string' ? value : JSON.stringify(value, null, 2);
                }

                async function start(command) {
                    const result = await window.orc.startTerminalSession({ command });
                    activeSessionID = result.session?.id ?? null;
                    offset = result.session?.nextOffset ?? 0;
                    render(result);
                }

                async function pollSession() {
                    if (!activeSessionID) {
                        render('No active session. Start one first.');
                        return;
                    }
                    const result = await window.orc.readTerminalSession({ sessionID: activeSessionID, offset });
                    offset = result.session?.nextOffset ?? offset;
                    render(result);
                }

                pwd?.addEventListener('click', async () => {
                    try {
                        await start('pwd');
                    } catch (error) {
                        render(String(error));
                    }
                });

                list?.addEventListener('click', async () => {
                    try {
                        await start('ls');
                    } catch (error) {
                        render(String(error));
                    }
                });

                sleep?.addEventListener('click', async () => {
                    try {
                        await start('echo started && sleep 20 && echo finished');
                    } catch (error) {
                        render(String(error));
                    }
                });

                poll?.addEventListener('click', async () => {
                    try {
                        await pollSession();
                    } catch (error) {
                        render(String(error));
                    }
                });

                stop?.addEventListener('click', async () => {
                    if (!activeSessionID) {
                        render('No active session to stop.');
                        return;
                    }
                    try {
                        const result = await window.orc.stopTerminalSession({ sessionID: activeSessionID });
                        render(result);
                    } catch (error) {
                        render(String(error));
                    }
                });

                render({
                    bridge: Object.keys(window.orc ?? {}),
                    permissions: window.orc?.environment?.permissions ?? []
                });
                """#

    private static let byteCountFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter
    }()

    private func fileSize(at url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values.fileSize ?? 0)
    }

    private func uniqueFileURL(in directory: URL, baseName: String, pathExtension: String) -> URL {
        let safeBaseName = baseName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        let fallbackName = safeBaseName.isEmpty ? "image-min" : safeBaseName
        var candidate = directory.appendingPathComponent(fallbackName).appendingPathExtension(pathExtension)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(fallbackName)-\(suffix)").appendingPathExtension(pathExtension)
            suffix += 1
        }
        return candidate
    }

    private func writeMinifiedImage(sourceURL: URL, outputURL: URL, quality: Double, maxDimension: Int) throws {
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension
        ]

        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }

        guard let destination = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }

        let destinationOptions: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(destination, image, destinationOptions as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private func resolveOrcSourceURL() -> URL? {
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app" {
            let distURL = bundleURL.deletingLastPathComponent()
            let workspaceURL = distURL.deletingLastPathComponent()
            if distURL.lastPathComponent == "dist", isOrcSourceRoot(workspaceURL) {
                return workspaceURL
            }
        }

        let currentURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        if isOrcSourceRoot(currentURL) {
            return currentURL
        }

        let knownURL = URL(fileURLWithPath: "/Users/vlad/Projects/ai/orc", isDirectory: true)
        if isOrcSourceRoot(knownURL) {
            return knownURL
        }

        return nil
    }

    private func isOrcSourceRoot(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path)
            && FileManager.default.fileExists(atPath: url.appendingPathComponent("Sources/Orc/App/OrcApp.swift").path)
    }

    private func captureClipboardIfNeeded(force: Bool = false) {
        let pasteboard = NSPasteboard.general
        guard force || pasteboard.changeCount != pasteboardChangeCount else { return }
        pasteboardChangeCount = pasteboard.changeCount

        guard let text = pasteboard.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            return
        }

        if clipboardHistory.first?.text == text {
            return
        }

        clipboardHistory.removeAll { $0.text == text }
        clipboardHistory.insert(ClipboardHistoryItem(text: text), at: 0)
        if clipboardHistory.count > 50 {
            clipboardHistory.removeLast(clipboardHistory.count - 50)
        }
        exportClipboardHistoryForWorkers()
        persist()
    }

    private func defaultModel(for worker: WorkerKind) -> String {
        switch worker {
        case .codex:
            sanitizedCodexModel(settings.codexModel)
        case .claude:
            settings.claudeModel ?? ""
        case .gemini:
            sanitizedGeminiModel(settings.geminiModel)
        }
    }

    private func defaultProvider(for worker: WorkerKind) -> String {
        switch worker {
        case .codex:
            sanitizedCodexProvider(settings.codexProvider)
        case .claude:
            "Anthropic"
        case .gemini:
            settings.geminiProvider ?? "Google"
        }
    }

    private func defaultTaskModel(for worker: WorkerKind) -> String {
        if let model = settings.taskModel,
           !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           isModel(model, compatibleWith: worker) {
            return model
        }
        return defaultModel(for: worker)
    }

    private func defaultTaskProvider(for worker: WorkerKind) -> String {
        if let provider = settings.taskProvider,
           !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           isProvider(provider, compatibleWith: worker) {
            return provider
        }
        return defaultProvider(for: worker)
    }

    private func defaultChatModel(for worker: WorkerKind) -> String {
        if let model = settings.chatModel,
           !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           isModel(model, compatibleWith: worker) {
            return model
        }
        return defaultModel(for: worker)
    }

    private func defaultChatProvider(for worker: WorkerKind) -> String {
        if let provider = settings.chatProvider,
           !provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           isProvider(provider, compatibleWith: worker) {
            return provider
        }
        return defaultProvider(for: worker)
    }

    private static func normalizedTaskModel(_ task: PMTask) -> PMTask {
        var copy = task
        switch copy.worker {
        case .codex:
            if copy.model.lowercased().hasPrefix("gemini-") {
                copy.model = AppSettings.defaultCodexModel
            }
            if copy.provider.lowercased() == "google" {
                copy.provider = "OpenAI"
            }
        case .gemini:
            if copy.model.isEmpty || copy.model == "gemini-3.5-pro" || copy.model == "gemini-3-pro-preview" {
                copy.model = AppSettings.defaultGeminiTaskModel
            }
            copy.provider = copy.provider.isEmpty ? "Google" : copy.provider
        case .claude:
            copy.provider = copy.provider.isEmpty ? "Anthropic" : copy.provider
        }
        return copy
    }

    private func sanitizedCodexModel(_ model: String?) -> String {
        let value = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value.isEmpty || value.lowercased().hasPrefix("gemini-") {
            return AppSettings.defaultCodexModel
        }
        return value
    }

    private func sanitizedCodexProvider(_ provider: String?) -> String {
        let value = provider?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value.isEmpty || value.lowercased() == "google" {
            return "OpenAI"
        }
        return value
    }

    private func sanitizedGeminiModel(_ model: String?) -> String {
        let value = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value.isEmpty || value == "gemini-3.5-pro" || value == "gemini-3-pro-preview" {
            return AppSettings.defaultGeminiTaskModel
        }
        return value
    }

    private func isModel(_ model: String, compatibleWith worker: WorkerKind) -> Bool {
        let value = model.lowercased()
        switch worker {
        case .codex:
            return !value.hasPrefix("gemini-")
        case .gemini:
            return value.hasPrefix("gemini-")
        case .claude:
            return !value.hasPrefix("gemini-") && !value.hasPrefix("gpt-")
        }
    }

    private func isProvider(_ provider: String, compatibleWith worker: WorkerKind) -> Bool {
        let value = provider.lowercased()
        switch worker {
        case .codex:
            return value != "google"
        case .gemini:
            return value == "google" || value.isEmpty
        case .claude:
            return value == "anthropic" || value.isEmpty
        }
    }

    private func start(_ task: PMTask) {
        let path: String
        switch task.worker {
        case .codex:
            path = settings.codexPath
        case .claude:
            path = settings.claudePath
        case .gemini:
            path = settings.geminiPath ?? AppSettings.defaultGeminiPath
        }
        guard FileManager.default.isExecutableFile(atPath: path) else {
            updateTask(task.id) { item in
                item.status = .failed
                item.errorMessage = "\(task.worker.displayName) CLI was not found at \(path)."
                item.updatedAt = Date()
            }
            messages.append(ChatMessage(
                role: .assistant,
                text: "\(task.worker.displayName) CLI path needs attention before I can run \"\(task.title)\".",
                taskID: task.id
            ))
            persist()
            return
        }

        updateTask(task.id) { item in
            item.status = .running
            item.updatedAt = Date()
        }

        let session = WorkerSession(taskID: task.id) { [weak self] event in
            self?.handle(event, taskID: task.id)
        }
        sessions[task.id] = session
        if let current = tasks.first(where: { $0.id == task.id }) {
            session.start(task: current, settings: settings)
        }
    }

    private func handle(_ event: WorkerEvent, taskID: UUID) {
        switch event {
        case .started(let processID):
            updateTask(taskID) { task in
                task.processID = processID
                task.status = .running
                task.updatedAt = Date()
            }
        case .output(let text):
            updateTask(taskID) { task in
                task.output += text
                task.updatedAt = Date()
            }
        case .question(let question):
            updateTask(taskID) { task in
                if !task.questions.contains(question) {
                    task.questions.append(question)
                }
                task.status = .blocked
                task.updatedAt = Date()
            }
            if let task = tasks.first(where: { $0.id == taskID }) {
                messages.append(ChatMessage(role: .worker, text: question, taskID: taskID))
                NotificationService.shared.send(
                    title: "\(task.worker.displayName) needs input",
                    body: task.title,
                    enabled: settings.notificationsEnabled
                )
            }
            persist()
        case .completed(let finalOutput):
            sessions[taskID] = nil
            refreshMusicLibraryFromDisk()
            playPendingMusicIfAvailable()
            let summary = summarize(finalOutput)
            updateTask(taskID) { task in
                task.status = .review
                task.resultSummary = summary
                task.processID = nil
                task.updatedAt = Date()
            }
            rememberTaskResult(taskID)
            if let task = tasks.first(where: { $0.id == taskID }) {
                messages.append(ChatMessage(role: .worker, text: summary, taskID: taskID))
                NotificationService.shared.send(
                    title: "\(task.worker.displayName) ready for review",
                    body: task.title,
                    enabled: settings.notificationsEnabled
                )
            }
            persist()
            runQueue()
        case .failed(let message):
            sessions[taskID] = nil
            updateTask(taskID) { task in
                task.status = .failed
                task.errorMessage = summarize(message)
                task.processID = nil
                task.updatedAt = Date()
            }
            if let task = tasks.first(where: { $0.id == taskID }) {
                messages.append(ChatMessage(role: .worker, text: "Failed: \(task.title)\n\(summarize(message))", taskID: taskID))
                NotificationService.shared.send(
                    title: "\(task.worker.displayName) failed",
                    body: task.title,
                    enabled: settings.notificationsEnabled
                )
            }
            persist()
            runQueue()
        }
        persist()
    }

    private func updateTask(_ id: UUID, mutate: (inout PMTask) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        mutate(&tasks[index])
        persist()
    }

    private func persist() {
        persistence.save(PersistedState(
            tasks: tasks,
            messages: messages,
            settings: settings,
            clipboardHistory: clipboardHistory,
            musicTracks: musicTracks,
            orchestratorMemory: orchestratorMemory
        ))
    }

    private func rememberTaskResult(_ taskID: UUID) {
        guard let task = tasks.first(where: { $0.id == taskID }) else { return }
        var entry = TaskMemoryEntry(task: task)
        if let existingIndex = orchestratorMemory.firstIndex(where: { $0.taskID == taskID }) {
            entry.id = orchestratorMemory[existingIndex].id
            entry.createdAt = orchestratorMemory[existingIndex].createdAt
            orchestratorMemory[existingIndex] = entry
        } else {
            orchestratorMemory.append(entry)
        }
        if orchestratorMemory.count > 500 {
            orchestratorMemory.removeFirst(orchestratorMemory.count - 500)
        }
    }

    private func ensureBundledMusicSources() {
        let bundledSources = [
            MusicSourceRecord(
                id: UUID(uuidString: "4B63AF29-8018-4490-8C41-6455CFF0133B")!,
                title: "Let Me Be",
                url: "https://music.youtube.com/search?q=let%20me%20be",
                kind: "youtubeMusic",
                addedAt: Date(timeIntervalSince1970: 0)
            )
        ]

        var sourceRecords = loadMusicSourceRecords()
        var changed = false

        for source in bundledSources {
            let sourceTitle = normalizedTitle(source.title)
            let alreadyExists = sourceRecords.contains { record in
                record.id == source.id
                    || record.url == source.url
                    || tracksMatch(normalizedTitle(record.title), sourceTitle)
            }

            if !alreadyExists {
                sourceRecords.append(source)
                changed = true
            }
        }

        guard changed else { return }

        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(sourceRecords)
            try data.write(to: musicSourcesURL, options: [.atomic])
        } catch {
            NSLog("Failed to write Orc music sources: \(error.localizedDescription)")
        }
    }

    private func summarize(_ text: String) -> String {
        let trimmed = cleanWorkerText(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 1200 else {
            return trimmed.isEmpty ? "No output was produced." : trimmed
        }

        let start = trimmed.index(trimmed.endIndex, offsetBy: -1200)
        return "...\n" + String(trimmed[start...])
    }

    private func cleanWorkerText(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .filter { !isMachineReadableNoise($0) }
            .joined(separator: "\n")
    }

    private func isMachineReadableNoise(_ line: String) -> Bool {
        let lowercased = line.lowercased()
        return line.first == "{"
            || line.first == "}"
            || lowercased.contains("\"type\":\"item.")
            || lowercased.contains("\"type\":\"turn.completed\"")
            || lowercased.contains("\"type\":\"web_search\"")
            || lowercased.contains("\"web_search\"")
            || lowercased.contains("\"usage\"")
            || lowercased.contains("\"input_tokens\"")
            || lowercased.contains("codex_mcp::rmcp_client")
            || lowercased.contains("codex_core_plugins::manifest")
    }
}

private enum MiniAppCommand {
    case addMusic(String)
    case playMusic(String)

    static func parse(_ input: String) -> MiniAppCommand? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercased = trimmed.lowercased()

        if isAddMusicCommand(lowercased),
           let title = extractedTitle(from: trimmed, commandPrefixes: ["add", "download", "dowlonad", "save", "додай", "добав", "добавь"]) {
            return .addMusic(title)
        }

        if isPlayMusicCommand(lowercased),
           let title = extractedTitle(from: trimmed, commandPrefixes: ["play", "увімкни", "включи", "заграй", "програй"]) {
            return .playMusic(title)
        }

        return nil
    }

    private static func isAddMusicCommand(_ lowercased: String) -> Bool {
        let hasAddVerb = lowercased.contains("add")
            || lowercased.contains("download")
            || lowercased.contains("dowlonad")
            || lowercased.contains("save")
            || lowercased.contains("додай")
            || lowercased.contains("добав")
        let mentionsMusic = lowercased.contains("music")
            || lowercased.contains("музик")
        let mentionsMiniAppDestination = lowercased.contains("to mini app")
            || lowercased.contains("to miniapp")
            || lowercased.contains("tominiapp")
            || lowercased.contains("to mini apps")
            || lowercased.contains("to miniapps")
            || lowercased.contains("tominiapps")
        return hasAddVerb && (mentionsMusic || mentionsMiniAppDestination)
    }

    private static func isPlayMusicCommand(_ lowercased: String) -> Bool {
        lowercased.hasPrefix("play ")
            || lowercased.hasPrefix("увімкни ")
            || lowercased.hasPrefix("включи ")
            || lowercased.hasPrefix("заграй ")
            || lowercased.hasPrefix("програй ")
    }

    private static func extractedTitle(from input: String, commandPrefixes: [String]) -> String? {
        if let quoted = quotedText(in: input), !quoted.isEmpty {
            return quoted
        }

        var title = input
        for prefix in commandPrefixes {
            if let range = title.range(of: prefix, options: [.caseInsensitive, .anchored]) {
                title.removeSubrange(range)
                break
            }
        }

        let connectorPhrases = [
            "and add it to music",
            "add it to music",
            "to music miniapps",
            "to music miniapp",
            "music miniapps",
            "music miniapp",
            "to mini apps",
            "to mini app",
            "to miniapps",
            "to miniapp",
            "tominiapps",
            "tominiapp",
            "mini apps",
            "mini app",
            "miniapps",
            "miniapp",
            "to music",
            "in music",
            "song",
            "у музику",
            "в музику",
            "до музики"
        ]
        for phrase in connectorPhrases {
            title = title.replacingOccurrences(of: phrase, with: "", options: [.caseInsensitive])
        }

        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func quotedText(in input: String) -> String? {
        let pairs = [("\"", "\""), ("'", "'"), ("“", "”"), ("«", "»")]
        for (opening, closing) in pairs {
            guard let start = input.range(of: opening) else { continue }
            guard let end = input[start.upperBound...].range(of: closing) else { continue }
            let quoted = input[start.upperBound..<end.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !quoted.isEmpty {
                return quoted
            }
        }
        return nil
    }
}

private struct RuntimeTerminalSessionSnapshot {
    var id: UUID
    var runtimeAppID: String
    var command: String
    var workingDirectory: String?
    var createdAt: Date
    var updatedAt: Date
    var processID: Int32?
    var isRunning: Bool
    var exitCode: Int32?
    var output: String
    var errorMessage: String?
}

enum RuntimeWebBridgeError: LocalizedError {
    case appUnavailable
    case permissionDenied(String)
    case invalidParameters(String)
    case unsupportedMethod(String)

    var errorDescription: String? {
        switch self {
        case .appUnavailable:
            return "Runtime web app is unavailable."
        case .permissionDenied(let permission):
            return "Permission denied: \(permission)"
        case .invalidParameters(let message):
            return "Invalid parameters: \(message)"
        case .unsupportedMethod(let method):
            return "Unsupported bridge method: \(method)"
        }
    }
}

// MARK: Delivery

extension AppStore {
    /// Changes whenever any file of the app changes; devices reload on a new value.
    func deliveryVersion(for app: MiniAppDefinition) -> String {
        guard let path = app.runtimeFolderPath else { return "" }
        let token = runtimeFolderVersionToken(at: URL(fileURLWithPath: path, isDirectory: true))
        return String(token.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-" })
    }

    /// Rewrites the app's manifest.json with new delivery targets and reloads apps.
    func setDeliveryTargets(_ targets: [DeliveryTarget], for app: MiniAppDefinition) throws {
        guard let path = app.runtimeFolderPath else { throw RuntimeWebBridgeError.appUnavailable }
        let url = URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("manifest.json")
        var manifest = try runtimeJSONDecoder().decode(RuntimeWebAppManifest.self, from: Data(contentsOf: url))
        manifest.targets = DeliveryTarget.normalized(targets.map(\.rawValue))
        try runtimeJSONEncoder().encode(manifest).write(to: url, options: .atomic)
        reloadRuntimeMiniApps(announceInChat: false)
    }
}
