import AppKit
import Combine
import Foundation

enum ChatConfiguration {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OrcPM/Chat", isDirectory: true)
    }
}

struct LocalChatMessage: Codable, Identifiable {
    var id = UUID()
    var isUser: Bool
    var text: String
    var startedAt: Date?
    var finishedAt: Date?
    var model: String?
    var feedback: String?
    var attachments: [String]?
    var attachmentPaths: [String]?
    var createdAppID: UUID?
    var activity: [ChatActivity]?
    /// A command the chat proposed, waiting for the user's approval or already decided.
    var shell: ChatShellRequest?
    /// Notes the reply added to or removed from memory, shown under it with an undo.
    var memoryChanges: [ChatMemoryChange]?
    /// A tool of an app the chat called, with its result.
    var toolCall: ChatToolCall?
    /// While an app is being written: the files so far and the total size, for the live progress. Cleared when the reply ends.
    var buildFiles: [ChatBuildFile]?
    var buildSize: Int?
}

/// One file of an app while the chat writes it.
struct ChatBuildFile: Codable, Equatable, Identifiable {
    var name: String
    var size: Int
    /// The end of what is written so far, readable.
    var tail: String
    var done: Bool
    var id: String { name }
}

struct LocalConversation: Codable, Identifiable {
    var id = UUID()
    var title = "New chat"
    var messages: [LocalChatMessage] = []
    var model: String?
    var effort: String?
    var memoryProject: String?
    /// Internet and connected services (MCP) for the reply; nil means on.
    var webAccess: Bool?
    var worker: WorkerKind?
}

extension Notification.Name {
    static let orcChatSelectionChanged = Notification.Name("OrcChatSelectionChanged")
}

/// What each app's chat is doing, keyed by app, so the toolbar can show it without loading the chat.
@MainActor
final class AppChatStatus: ObservableObject {
    static let shared = AppChatStatus()
    enum State { case running, replied, failed }
    @Published var states: [UUID: State] = [:]
}

@MainActor
final class ChatStore: ObservableObject {
    static let shared = ChatStore()
    private static var appSessions: [UUID: ChatStore] = [:]

    private static var tabStores: [UUID: ChatStore] = [:]
    private static var sharedTab: UUID?
    /// After a relaunch: the conversation each restored Chat tab had open, picked up when its store is created.
    static var pendingSelections: [UUID: UUID] = [:]

    /// The conversation a Chat tab is showing, for saving the workspace.
    static func selectedConversation(forTab tabID: UUID) -> UUID? { tabStores[tabID]?.selectedID }

    /// The first Chat tab uses the shared store; further tabs get their own store and a fresh conversation.
    static func forTab(_ tabID: UUID) -> ChatStore {
        if let store = tabStores[tabID] { return store }
        let store: ChatStore
        if sharedTab == nil || sharedTab == tabID {
            sharedTab = tabID
            store = .shared
        } else {
            store = ChatStore(freshTab: true)
        }
        tabStores[tabID] = store
        if let wanted = pendingSelections.removeValue(forKey: tabID) { store.restoreSelection(wanted) }
        return store
    }

    static func releaseTab(_ tabID: UUID) {
        let store = tabStores.removeValue(forKey: tabID)
        if sharedTab == tabID { sharedTab = nil }
        // A closed tab's replies have nowhere to go: stop them rather than leave them running unseen.
        if let store, store !== shared, !tabStores.values.contains(where: { $0 === store }) { store.stopAll() }
    }

    static func forMiniApp(_ app: MiniAppDefinition) -> ChatStore {
        if let session = appSessions[app.id] {
            session.miniApp = app
            return session
        }
        let session = ChatStore(miniApp: app)
        appSessions[app.id] = session
        return session
    }

    @Published var draft = ""
    @Published var pendingAttachments: [URL] = []
    @Published var conversations: [LocalConversation] = []
    @Published var selectedID: UUID?
    /// Conversations this store has opened. Only these are written back, so stores sharing a file never clobber each other.
    private var touched: Set<UUID> = []
    @Published private(set) var runningIDs: Set<UUID> = [] {
        didSet {
            publishActivity()
            for id in runningIDs.subtracting(oldValue) { islandStatus(id, detail: nil) }
            for id in oldValue.subtracting(runningIDs) { islandStarts[id] = nil; IslandService.shared.end(appID: IslandService.noticesID, key: "chat-\(id.uuidString)", announceStop: false) }
        }
    }
    private var islandStarts: [UUID: Date] = [:]
    private static func isBookkeepingStep(_ step: ChatActivity) -> Bool {
        step.kind == "log" && ["Session started", "Turn finished", "Model is working"].contains(step.title)
    }

    /// Shows a running Orc chat in the island: its title, the step it is on and how long it has run.
    private func islandStatus(_ chatID: UUID, detail: String?) {
        guard AppStore.shared.settings.islandEnabled ?? true else { return }
        let started = islandStarts[chatID] ?? Date()
        islandStarts[chatID] = started
        let title = miniApp?.name ?? conversations.first { $0.id == chatID }?.title ?? "Chat"
        var content = IslandContent(icon: miniApp?.icon.isEmpty == false ? miniApp?.icon : "bubble.left.and.text.bubble.right",
                                    title: "Orc · \(title)", subtitle: detail ?? "Working")
        content.startedAt = started
        if miniApp == nil { content.image = AgentIcons.orc }
        IslandService.shared.update(appID: IslandService.noticesID, key: "chat-\(chatID.uuidString)", content: content)
    }
    /// Replies that ended while no chat view showed this store, by conversation: true when it failed.
    private var unseen: [UUID: Bool] = [:]
    private var viewers = 0
    @Published private(set) var queued: [UUID: [String]] = [:]
    @Published private(set) var error: String?
    private final class Run {
        let token = UUID()
        var session: ChatReplySession?
    }
    /// One run per conversation, so several chats can work at the same time.
    private var runs: [UUID: Run] = [:]
    private var queuedFiles: [UUID: [[URL]]] = [:]
    var running: Bool { selectedID.map(runningIDs.contains) ?? false }
    var queuedMessages: [String] { selectedID.flatMap { queued[$0] } ?? [] }
    private var miniApp: MiniAppDefinition?
    private let directory: URL
    private let file: URL
    let memory = ChatMemory(directory: ChatMemory.defaultDirectory)

    /// The chat's own memory list besides the global one: its app, else the project it started in.
    func localMemoryScope(for conversation: LocalConversation) -> ChatMemoryScope? {
        ChatMemoryScope.local(appID: miniApp?.id, projectPath: conversation.memoryProject)
    }

    /// What the local list is called in the editor and the prompt.
    func localMemoryName(for conversation: LocalConversation) -> String? {
        if let miniApp { return "the app \(miniApp.name)" }
        return conversation.memoryProject.map { "the project \(URL(fileURLWithPath: $0).lastPathComponent)" }
    }

    func toggleWebAccess() {
        guard let i = conversations.firstIndex(where: { $0.id == selectedID }) else { return }
        conversations[i].webAccess = conversations[i].webAccess == false
        save()
    }

    /// Reverts one memory change of a reply (or restores it after an undo).
    func toggleMemoryChange(_ messageID: UUID, change changeID: UUID) {
        guard let i = conversations.firstIndex(where: { $0.messages.contains { $0.id == messageID } }),
              let j = conversations[i].messages.firstIndex(where: { $0.id == messageID }),
              let k = conversations[i].messages[j].memoryChanges?.firstIndex(where: { $0.id == changeID }),
              var change = conversations[i].messages[j].memoryChanges?[k] else { return }
        let scope = change.scope == "local" ? localMemoryScope(for: conversations[i]) ?? .global : .global
        do {
            if change.undone == true {
                var redo = change
                redo.action = change.action == "add" ? "forget" : "add"
                try memory.undo(redo, in: scope)
                change.undone = nil
            } else {
                try memory.undo(change, in: scope)
                change.undone = true
            }
        } catch { self.error = "Could not change memory: \(error.localizedDescription)"; return }
        conversations[i].messages[j].memoryChanges?[k] = change
        save()
    }

    /// Saves the memory blocks of a finished reply.
    private func applyMemory(_ updates: [ChatMemory.Update], local: ChatMemoryScope?) -> [ChatMemoryChange] {
        var changes: [ChatMemoryChange] = []
        for update in updates {
            let scope = update.local ? local ?? .global : .global
            do { changes += try memory.apply(update, to: scope) }
            catch { AppLog.error("Could not save chat memory: \(error.localizedDescription)", source: "chat") }
        }
        return changes
    }

    private var settingsObserver: AnyCancellable?
    private var modelCache: [WorkerKind: [ChatModelOption]] = [:]

    private var defaultEngine: WorkerKind { WorkerKind.chatEngine(chosen: AppStore.shared.settings.chatWorker) { $0.chatExecutable != nil } }
    var engine: WorkerKind { current?.worker ?? defaultEngine }
    var models: [ChatModelOption] { models(for: engine) }
    private func models(for engine: WorkerKind) -> [ChatModelOption] {
        if let cached = modelCache[engine] { return cached }
        let options = engine.chatModels
        modelCache[engine] = options
        return options
    }
    /// A conversation keeps its model id; an id from the other engine falls back to this engine's default.
    var selectedModel: String { WorkerKind.resolvedChatModel(current?.model, in: models, default: defaultModel) }
    /// What a chat starts with: the model chosen in Settings for this engine, else the engine's own default.
    var defaultModel: String {
        defaultModel(for: engine)
    }
    private func defaultModel(for engine: WorkerKind) -> String {
        WorkerKind.resolvedChatModel(AppStore.shared.settings.defaultChatModels?[engine.rawValue], in: models(for: engine), default: engine.defaultChatModel)
    }

    func setConversationWorker(_ worker: WorkerKind) {
        guard let index = conversations.firstIndex(where: { $0.id == selectedID }) else { return }
        conversations[index].worker = worker
        save()
    }
    var selectedModelName: String { models.first { $0.id == selectedModel }?.name ?? selectedModel }

    var reasoningLevels: [String] { models.first { $0.id == selectedModel }?.efforts ?? ["low", "medium", "high"] }
    var effort: String {
        WorkerKind.resolvedChatEffort(current?.effort ?? AppStore.shared.settings.defaultChatEfforts?[engine.rawValue], levels: reasoningLevels)
    }

    func configure(effort: String) {
        guard let i = conversations.firstIndex(where: { $0.id == selectedID }) else { return }
        if reasoningLevels.contains(effort) { conversations[i].effort = effort }
        save()
    }

    func feedback(_ messageID: UUID, value: String) {
        guard let i = conversations.firstIndex(where: { $0.id == selectedID }),
              let j = conversations[i].messages.firstIndex(where: { $0.id == messageID }) else { return }
        conversations[i].messages[j].feedback = conversations[i].messages[j].feedback == value ? nil : value
        save()
    }

    func selectModel(_ id: String) {
        guard models.contains(where: { $0.id == id }),
              let index = conversations.firstIndex(where: { $0.id == selectedID }) else { return }
        conversations[index].model = id
        save()
    }

    var current: LocalConversation? { conversations.first { $0.id == selectedID } }

    /// How full the model's context window is, from the latest finished reply of the selected conversation.
    /// Claude reports the size of its last model call and its window; Codex only its turn input, with the window in its model cache.
    var contextUsage: (used: Int, limit: Int)? {
        guard let reply = current?.messages.last(where: { $0.activity?.contains { $0.title == "Turn finished" } == true }),
              let steps = reply.activity,
              let detail = steps.last(where: { $0.title == "Turn finished" })?.detail else { return nil }
        func number(_ pattern: String) -> Int? {
            guard let match = detail.range(of: pattern, options: .regularExpression) else { return nil }
            return Int(detail[match].filter(\.isNumber))
        }
        guard let used = number("context \\d+") ?? number("input \\d+"), used > 0 else { return nil }
        let limit = number("window \\d+") ?? WorkerKind.contextWindow(engine: engine, model: reply.model)
        return (used, limit)
    }

    private init(miniApp: MiniAppDefinition? = nil, freshTab: Bool = false) {
        self.miniApp = miniApp
        directory = miniApp.map {
            ChatConfiguration.directory.appendingPathComponent("AppSessions", isDirectory: true)
                .appendingPathComponent($0.id.uuidString, isDirectory: true)
        } ?? ChatConfiguration.directory
        file = directory.appendingPathComponent("conversations.json")
        settingsObserver = AppStore.shared.$settings.map(\.chatWorker).removeDuplicates()
            .sink { [weak self] _ in self?.objectWillChange.send() }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: file.path) {
                conversations = try JSONDecoder().decode([LocalConversation].self, from: Data(contentsOf: file))
                Self.expirePendingCommands(&conversations)
                conversations.removeAll { $0.messages.isEmpty }
            }
        } catch { self.error = "Could not load saved chats: \(error.localizedDescription)" }
        // A stopped process cannot resume after relaunch. Preserve partial replies without a perpetual spinner.
        for i in conversations.indices {
            conversations[i].messages.removeAll { !$0.isUser && $0.text.isEmpty && $0.finishedAt == nil }
            for j in conversations[i].messages.indices where !conversations[i].messages[j].isUser
                && conversations[i].messages[j].startedAt != nil && conversations[i].messages[j].finishedAt == nil {
                conversations[i].messages[j].finishedAt = Date()
            }
        }
        selectedID = freshTab ? nil : conversations.first?.id
        if let selectedID { touched.insert(selectedID) }
        if conversations.isEmpty || freshTab { newChat(forceNew: freshTab) }
        else { save() }
    }

    /// Shows a conversation that was open before the relaunch, instead of the empty chat a new tab starts with.
    func restoreSelection(_ id: UUID) {
        guard conversations.contains(where: { $0.id == id }) else { return }
        conversations.removeAll { $0.messages.isEmpty && $0.id != id && $0.id == selectedID }
        selectedID = id
        touched.insert(id)
        NotificationCenter.default.post(name: .orcChatSelectionChanged, object: nil)
    }

    func newChat(forceNew: Bool = false) {
        if !forceNew, let current, current.messages.isEmpty { return }
        var chat = LocalConversation()
        if miniApp == nil { chat.memoryProject = AppStore.shared.settings.selectedProjectPath }
        conversations.insert(chat, at: 0)
        selectedID = chat.id
        touched.insert(chat.id)
        save()
        NotificationCenter.default.post(name: .orcChatSelectionChanged, object: nil)
    }

    /// Removes a conversation that is not answering; the selection moves to the next one, or a fresh chat.
    func delete(_ id: UUID) {
        guard !runningIDs.contains(id), let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations.remove(at: index)
        touched.remove(id)
        queued[id] = nil
        queuedFiles[id] = nil
        if selectedID == id {
            selectedID = conversations.isEmpty ? nil : conversations[min(index, conversations.count - 1)].id
        }
        if conversations.isEmpty { newChat(forceNew: true) } else { save() }
    }

    /// Picks up conversations other stores created or changed.
    func reloadHistory() {
        guard let disk = try? JSONDecoder().decode([LocalConversation].self, from: Data(contentsOf: file)) else { return }
        let mine = Dictionary(uniqueKeysWithValues: conversations.map { ($0.id, $0) })
        let diskIDs = Set(disk.map(\.id))
        conversations = disk.map { touched.contains($0.id) ? (mine[$0.id] ?? $0) : $0 }
            + conversations.filter { !diskIDs.contains($0.id) }
    }

    func select(_ id: UUID) {
        touched.insert(id)
        selectedID = id
        NotificationCenter.default.post(name: .orcChatSelectionChanged, object: nil)
    }

    func isRunning(_ id: UUID) -> Bool { runningIDs.contains(id) }

    /// Sends now, or queues behind the reply that is still being generated in this conversation.
    func send(_ text: String, files: [URL] = []) {
        guard let chatID = selectedID else { return }
        submit(text, files: files, chatID: chatID)
    }

    private func submit(_ text: String, files: [URL], chatID: UUID) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if runningIDs.contains(chatID) {
            queued[chatID, default: []].append(text)
            queuedFiles[chatID, default: []].append(files)
            return
        }
        start(text, files: files, chatID: chatID)
    }

    /// Writes a reply whose app could not be installed next to the Orc log, so the generated code is not lost.
    static func saveFailedReply(_ text: String, now: Date = Date()) -> URL? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let url = LogStore.shared.fileURL.deletingLastPathComponent().appendingPathComponent("failed-app-\(formatter.string(from: now)).txt")
        return (try? text.write(to: url, atomically: true, encoding: .utf8)) == nil ? nil : url
    }

    /// The files of an app being streamed, in the order they are written: index.html from "html", the rest from "files".
    /// The code sits in JSON strings, where every quote inside is escaped, so a bare `"name.ext": "` is always a key.
    static func buildFiles(_ raw: String) -> [ChatBuildFile] {
        guard let regex = try? NSRegularExpression(pattern: #""(html|[^"\\\s]+\.[A-Za-z0-9]{1,5})"\s*:\s*""#) else { return [] }
        let text = raw as NSString
        let matches = regex.matches(in: raw, range: NSRange(location: 0, length: text.length))
        return matches.enumerated().map { index, match in
            let name = text.substring(with: match.range(at: 1))
            let start = match.range.location + match.range.length
            let end = index + 1 < matches.count ? matches[index + 1].range.location : text.length
            var body = text.substring(with: NSRange(location: start, length: end - start))
            let done = index + 1 < matches.count
            // A finished file ends at its closing quote; what follows is the JSON around the next key.
            if done, let close = body.range(of: #"(?<!\\)"\s*[,}]"#, options: .regularExpression) { body = String(body[..<close.lowerBound]) }
            return ChatBuildFile(name: name == "html" ? "index.html" : name, size: body.utf8.count,
                                 tail: readablePreview(body, limit: 1500), done: done)
        }
    }

    /// The end of the app code being streamed, readable: the code sits inside a JSON string, so its escapes are undone for display.
    static func readablePreview(_ raw: String, limit: Int = 4000) -> String {
        String(raw.suffix(limit))
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\t", with: "  ")
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\/", with: "/")
    }

    /// Requests left over from an earlier launch are stale: what they were for is gone, so they never run.
    static func expirePendingCommands(_ conversations: inout [LocalConversation]) {
        for i in conversations.indices {
            for j in conversations[i].messages.indices where conversations[i].messages[j].toolCall?.status == "running" {
                conversations[i].messages[j].toolCall?.status = "failed"
                conversations[i].messages[j].toolCall?.result = "Interrupted when Orc closed."
            }
            for j in conversations[i].messages.indices where conversations[i].messages[j].shell?.status == "pending" || conversations[i].messages[j].shell?.status == "running" {
                conversations[i].messages[j].shell?.status = "expired"
            }
        }
    }

    /// Runs the command the user approved, then tells the chat what happened so it can carry on.
    func approveShell(_ messageID: UUID) {
        guard let i = conversations.firstIndex(where: { $0.messages.contains { $0.id == messageID } }),
              let j = conversations[i].messages.firstIndex(where: { $0.id == messageID }),
              var request = conversations[i].messages[j].shell, request.status == "pending" else { return }
        let chatID = conversations[i].id
        request.status = "running"
        conversations[i].messages[j].shell = request
        save()
        let folder = URL(fileURLWithPath: request.folder ?? directory.path, isDirectory: true)
        let command = request.command
        Task { @MainActor in
            let result = await ChatShellRunner.run(command, in: folder)
            guard let i = self.conversations.firstIndex(where: { $0.id == chatID }),
                  let j = self.conversations[i].messages.firstIndex(where: { $0.id == messageID }) else { return }
            var done = self.conversations[i].messages[j].shell ?? request
            done.status = "done"
            done.exitCode = result.exitCode
            done.output = result.output
            done.timedOut = result.timedOut
            self.conversations[i].messages[j].shell = done
            self.save()
            let ending = result.timedOut ? "It was stopped after \(Int(ChatShellRunner.timeout)) seconds." : "Exit code \(result.exitCode)."
            self.submit("\(ChatToolCall.ranPrefix)\(command)\n\(ending)\nOutput:\n\(result.output.isEmpty ? "(no output)" : result.output)", files: [], chatID: chatID)
        }
    }

    /// Runs the tool in the app's page and tells the chat the result so it can carry on, within a limit of calls per user message.
    private func runTool(_ call: ChatToolCall, messageID: UUID, chatID: UUID) {
        let chain = conversations.first { $0.id == chatID }.map { conversation in
            conversation.messages.reversed().prefix { !($0.isUser && !$0.text.hasPrefix(ChatToolCall.followUpPrefix)) }.filter { $0.toolCall != nil }.count
        } ?? 0
        Task { @MainActor in
            var outcome: (ok: Bool, text: String)
            var images: [URL] = []
            if chain > ChatToolCall.maxChain {
                outcome = (false, "Too many tool calls in a row; stopped.")
            } else if call.appID == ChatToolCall.hostID {
                outcome = LogStore.shared.runTool(
                    arguments: call.arguments,
                    resolveApp: { name in
                        AppStore.shared.allMiniApps.first {
                            $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.runtimeID == name || $0.id.uuidString == name
                        }?.logKey
                    },
                    appName: { key in AppStore.shared.allMiniApps.first { $0.logKey == key }?.name ?? key }
                )
            } else if call.tool == ChatToolCall.screenshotTool, let app = AppStore.shared.miniApp(with: call.appID) {
                let args = (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))) as? [String: Any] ?? [:]
                let result = await AppTestRunner.inspect(app, script: args["script"] as? String, selector: args["selector"] as? String,
                                                         waitMs: (args["wait"] as? Int) ?? 300)
                outcome = (result.ok, result.text)
                images = result.screenshot.map { [$0] } ?? []
            } else if let app = AppStore.shared.miniApp(with: call.appID) {
                let key = app.logKey
                AppLog.info("Tool \(call.tool) called with \(call.arguments)", source: "tool", app: key)
                let generated = self.conversations.first { $0.id == chatID }?.messages.first { $0.id == messageID }?.attachmentPaths ?? []
                switch ChatToolCall.inlineFiles(in: ChatToolCall.resolveGenerated(call.arguments, paths: generated)) {
                case .success(let arguments): outcome = await AppToolRunner.run(tool: call.tool, arguments: arguments, in: app)
                case .failure(let error): outcome = (false, error.message)
                }
                let summary = String(outcome.text.prefix(300))
                if outcome.ok { AppLog.info("Tool \(call.tool) done: \(summary)", source: "tool", app: key) }
                else { AppLog.error("Tool \(call.tool) failed: \(summary)", source: "tool", app: key) }
            } else {
                outcome = (false, "The app no longer exists.")
            }
            guard let i = self.conversations.firstIndex(where: { $0.id == chatID }),
                  let j = self.conversations[i].messages.firstIndex(where: { $0.id == messageID }) else { return }
            self.conversations[i].messages[j].toolCall?.status = outcome.ok ? "done" : "failed"
            self.conversations[i].messages[j].toolCall?.result = outcome.text
            self.save()
            guard chain <= ChatToolCall.maxChain else { return }
            self.submit("\(ChatToolCall.followUpPrefix)\(call.tool) in \(call.appName) \(outcome.ok ? "succeeded" : "failed"):\n\(outcome.text)", files: images, chatID: chatID)
        }
    }

    /// The files a message carries, as lines the chat can read: their paths are what it passes to app tools.
    static func fileLines(_ message: LocalChatMessage) -> String {
        let paths = (message.attachmentPaths ?? []).filter { FileManager.default.fileExists(atPath: $0) }
        guard !paths.isEmpty else { return "" }
        return "\n" + paths.map { "[\(message.isUser ? "Attached" : "Generated") file: \($0)]" }.joined(separator: "\n")
    }

    /// Images the Codex CLI generated during a reply (its image tool saves them under ~/.codex/generated_images/<thread>),
    /// copied to the chat attachments so they stay with the conversation.
    static func collectGeneratedImages(for message: LocalChatMessage) -> [URL] {
        guard let thread = message.activity?.first(where: { $0.id == "thread" })?.detail, !thread.isEmpty,
              !thread.contains("/"), let started = message.startedAt else { return [] }
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/generated_images/\(thread)", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let target = ChatConfiguration.directory.appendingPathComponent("Attachments", isDirectory: true)
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        return files
            .filter { ["png", "jpg", "jpeg", "webp"].contains($0.pathExtension.lowercased()) }
            .filter { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) >= started.addingTimeInterval(-2) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { file in
                let copy = target.appendingPathComponent("Generated \(UUID().uuidString.prefix(8)).\(file.pathExtension.lowercased())")
                return (try? FileManager.default.copyItem(at: file, to: copy)) != nil ? copy : file
            }
    }

    /// Messages Orc sends to the chat on its own (tool results, test failures, command output), as opposed to the user's.
    static let automaticPrefixes = [AppTestReport.followUpPrefix, ChatToolCall.followUpPrefix, ChatToolCall.ranPrefix]

    /// Fix rounds already spent on the current user request: follow-ups with test results since the user last wrote.
    private func testRounds(in chatID: UUID) -> Int {
        guard let conversation = conversations.first(where: { $0.id == chatID }) else { return 0 }
        return conversation.messages.reversed()
            .prefix { !($0.isUser && !Self.automaticPrefixes.contains(where: $0.text.hasPrefix)) }
            .filter { $0.isUser && $0.text.hasPrefix(AppTestReport.followUpPrefix) }.count
    }

    /// What the user last asked for in this conversation, without attachments.
    private func lastUserRequest(in chatID: UUID) -> String? {
        conversations.first(where: { $0.id == chatID })?.messages.last { $0.isUser && !Self.automaticPrefixes.contains(where: $0.text.hasPrefix) }
            .map { $0.text.components(separatedBy: "\n\nAttached file:").first ?? $0.text }
    }

    /// A change the chat made whose tests are not settled yet, by conversation: the app and the notice to post once they are.
    private struct PendingChange { let appID: UUID; let title: String; let body: String; var lastFailures: String? }
    private var pendingChanges: [UUID: PendingChange] = [:]

    /// Ends a change: posts its notice (with the test outcome) and lets the app's tab show its banners again.
    private func settleChange(_ chatID: UUID, failing: String? = nil) {
        guard let change = pendingChanges.removeValue(forKey: chatID) else { return }
        AppTestCenter.shared.setFixing(change.appID, false)
        let app = AppStore.shared.miniApp(with: change.appID)
        AppNotices.shared.post(title: change.title + (failing == nil ? "" : ", tests failing"),
                               body: failing ?? change.body, appID: change.appID, appName: app?.name,
                               status: failing == nil ? .success : .error)
    }

    /// After the chat changed an app: runs its tests, shows the outcome under the reply and, when something failed, sends
    /// the failures back so the chat fixes them first. The "updated" notice waits until the tests pass or Orc gives up.
    private func checkChange(_ app: MiniAppDefinition, title: String, body: String, after changedAt: Date, messageID: UUID, chatID: UUID) {
        let previous = pendingChanges[chatID]
        pendingChanges[chatID] = PendingChange(appID: app.id, title: title, body: body, lastFailures: previous?.appID == app.id ? previous?.lastFailures : nil)
        guard AppStore.shared.settings.appTestsEnabled ?? true else { settleChange(chatID); return }
        AppTestCenter.shared.setFixing(app.id, true)
        let marker = "\n\nRunning tests…"
        func update(_ change: (inout LocalChatMessage) -> Void) {
            guard let i = conversations.firstIndex(where: { $0.id == chatID }),
                  let j = conversations[i].messages.firstIndex(where: { $0.id == messageID }) else { return }
            change(&conversations[i].messages[j])
            save()
        }
        update { $0.text += marker }
        let appID = app.id
        Task { @MainActor in
            // Let the install reload the app before the page is looked at.
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let app = AppStore.shared.miniApp(with: appID), let report = await AppTestRunner.run(app, since: changedAt) else {
                update { $0.text = $0.text.replacingOccurrences(of: marker, with: "") }
                self.settleChange(chatID)
                return
            }
            let maxRounds = AppStore.shared.settings.appTestFixRounds ?? AppTestReport.maxFixRounds
            let rounds = self.testRounds(in: chatID)
            let signature = report.failureSignature
            // The same failures twice in a row: the chat is stuck (often on a test the request made outdated); ask the user.
            let repeated = !report.failed.isEmpty && self.pendingChanges[chatID]?.lastFailures == signature
            self.pendingChanges[chatID]?.lastFailures = signature
            let retry = !report.failed.isEmpty && rounds < maxRounds && !repeated
            var summary = report.summary
            if !report.failed.isEmpty {
                if retry { summary += "\nSending the failures back to fix (round \(rounds + 1) of \(maxRounds))." }
                else if repeated { summary += "\nThe same tests failed again after a fix, so Orc stopped. If a test checks something you asked to change, say \"update the test\"; otherwise say how to go on." }
                else { summary += "\nStill failing after \(maxRounds) fix rounds, so Orc stopped. Say how to go on." }
            }
            update { $0.text = $0.text.replacingOccurrences(of: marker, with: "") + "\n\n" + summary }
            guard retry else {
                self.settleChange(chatID, failing: report.failed.isEmpty ? nil : report.headline)
                return
            }
            let images = report.screenshots.map { URL(fileURLWithPath: $0) }
            self.submit(report.followUp(round: rounds + 1, of: maxRounds, request: self.lastUserRequest(in: chatID)), files: images, chatID: chatID)
        }
    }

    func denyShell(_ messageID: UUID) {
        guard let i = conversations.firstIndex(where: { $0.messages.contains { $0.id == messageID } }),
              let j = conversations[i].messages.firstIndex(where: { $0.id == messageID }),
              conversations[i].messages[j].shell?.status == "pending" else { return }
        conversations[i].messages[j].shell?.status = "denied"
        save()
    }

    private func start(_ text: String, files: [URL], chatID: UUID) {
        guard let index = conversations.firstIndex(where: { $0.id == chatID }) else { return }
        error = nil
        let engine = conversations[index].worker ?? defaultEngine
        guard let executable = engine.chatExecutable else {
            error = engine.installHint
            return
        }
        let scopedApp = miniApp
        let localScope = localMemoryScope(for: conversations[index])
        let memoryPrompt: String
        do {
            memoryPrompt = ChatMemory.prompt(global: try memory.read(.global), local: try localScope.map { try memory.read($0) },
                                             localName: localMemoryName(for: conversations[index]))
        } catch { self.error = "Could not load chat memory: \(error.localizedDescription)"; return }
        // Antigravity has no switch for it; it keeps its own tools.
        let webAccess = conversations[index].webAccess != false && engine != .antigravity
        if conversations[index].messages.isEmpty { conversations[index].title = String(text.prefix(48)) }
        var input = text
        var imagePaths: [String] = []
        for file in files {
            if ["png", "jpg", "jpeg", "webp", "gif"].contains(file.pathExtension.lowercased()) {
                imagePaths.append(file.path)
            } else {
                do {
                    let data = try Data(contentsOf: file)
                    guard data.count <= 1_000_000, let contents = String(data: data, encoding: .utf8) else {
                        error = "Attach UTF-8 text files up to 1 MB, or images."
                        return
                    }
                    input += "\n\nAttached file: \(file.lastPathComponent)\n<attachment>\n\(contents)\n</attachment>"
                } catch { self.error = "Could not read \(file.lastPathComponent)."; return }
            }
        }
        // The newest images already in the conversation go along too, so "edit that image" works without attaching it again.
        let earlier = conversations[index].messages.suffix(10).flatMap { $0.attachmentPaths ?? [] }
            .filter { ["png", "jpg", "jpeg", "webp"].contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) && FileManager.default.fileExists(atPath: $0) && !imagePaths.contains($0) }
        imagePaths += earlier.suffix(2)
        conversations[index].messages.append(LocalChatMessage(isUser: true, text: input, attachments: files.map(\.lastPathComponent), attachmentPaths: files.map(\.path)))
        let context = conversations[index].messages.suffix(24).map {
            "\($0.isUser ? "User" : "Assistant"):\n\($0.text)" + Self.fileLines($0)
        }.joined(separator: "\n\n")
        let models = models(for: engine)
        let model = WorkerKind.resolvedChatModel(conversations[index].model, in: models, default: defaultModel(for: engine))
        let levels = models.first { $0.id == model }?.efforts ?? ["low", "medium", "high"]
        let effort = WorkerKind.resolvedChatEffort(conversations[index].effort ?? AppStore.shared.settings.defaultChatEfforts?[engine.rawValue], levels: levels)
        let reply = LocalChatMessage(isUser: false, text: "", startedAt: Date(), model: model)
        conversations[index].messages.append(reply)
        save()
        let run = Run()
        runs[chatID] = run
        runningIDs.insert(chatID)
        // Let the message and the reply bubble reach the screen first; building the prompt and starting the CLI come right after.
        Task { @MainActor [self] in
        try? await Task.sleep(nanoseconds: 20_000_000)
        guard runs[chatID]?.token == run.token else { return }
        var settings = AppSettings.defaults
        switch engine {
        case .codex: settings.codexPath = executable
        case .claude: settings.claudePath = executable
        case .antigravity: settings.antigravityPath = executable
        }
        let shellEnabled = AppStore.shared.settings.chatShellEnabled == true
        settings.chatShellEnabled = shellEnabled
        let session = ChatReplySession { [weak self] event in
            guard let self, self.runs[chatID]?.token == run.token else { return }
            guard let i = self.conversations.firstIndex(where: { $0.id == chatID }),
                  let j = self.conversations[i].messages.firstIndex(where: { $0.id == reply.id }) else {
                // The reply is gone from the list, but the run still has to end, or the chat stays busy.
                switch event {
                case .completed, .failed: self.finish(chatID)
                default: break
                }
                return
            }
            switch event {
            case .started: break
            case .activity(let step):
                var steps = self.conversations[i].messages[j].activity ?? []
                if let k = steps.firstIndex(where: { $0.id == step.id }) { steps[k] = step } else { steps.append(step) }
                self.conversations[i].messages[j].activity = Array(steps.suffix(300))
                if step.running, !ChatStore.isBookkeepingStep(step) {
                    self.islandStatus(chatID, detail: [step.title, step.detail].compactMap { $0 }.joined(separator: ": ").prefix(140).description)
                }
            case .updated(let text):
                // A late chunk must not overwrite the finished reply.
                guard self.conversations[i].messages[j].finishedAt == nil else { return }
                let pieces = ChatMemory.streamingText(text).components(separatedBy: ChatMiniAppArtifact.marker)
                let visible = (pieces.first ?? text)
                    .components(separatedBy: ChatGitCommand.marker).first?
                    .components(separatedBy: ChatShellRequest.marker).first?
                    .components(separatedBy: ChatToolCall.marker).first ?? text
                let hasCode = pieces.count > 1
                self.conversations[i].messages[j].text = visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (hasCode ? "Building the app…" : visible) : visible
                if hasCode {
                    let code = pieces.dropFirst().joined(separator: ChatMiniAppArtifact.marker)
                    self.conversations[i].messages[j].buildFiles = Self.buildFiles(code)
                    self.conversations[i].messages[j].buildSize = code.utf8.count
                }
            case .completed(let text):
                self.conversations[i].messages[j].finishedAt = Date()
                let generated = Self.collectGeneratedImages(for: self.conversations[i].messages[j])
                if !generated.isEmpty {
                    self.conversations[i].messages[j].attachments = generated.map(\.lastPathComponent)
                    self.conversations[i].messages[j].attachmentPaths = generated.map(\.path)
                }
                self.conversations[i].messages[j].buildFiles = nil
                self.conversations[i].messages[j].buildSize = nil
                let remembered = ChatMemory.extract(text)
                let changes = self.applyMemory(remembered.updates, local: localScope)
                self.conversations[i].messages[j].memoryChanges = changes.isEmpty ? nil : changes
                let response = remembered.visible
                let git = ChatGitCommand.extract(from: response)
                let afterGit = git?.visibleText ?? response
                // A proposed command waits for the user's approval; it only counts when the setting is on.
                let shell = shellEnabled ? ChatShellRequest.extract(from: afterGit) : nil
                let afterShell = shell?.visibleText ?? afterGit

                let tool = ChatToolCall.extract(from: afterShell, scopedApp: scopedApp) { AppStore.shared.miniApp(with: $0) }
                let text = tool?.visibleText ?? afterShell
                var installFailed = false
                do {
                    if let result = try ChatMiniAppArtifact.extract(from: text) {
                        let app = try AppStore.shared.installChatMiniApp(result.artifact, scopedApp: scopedApp)
                        self.conversations[i].messages[j].text = (result.visibleText.isEmpty ? "Installed \(app.name)." : result.visibleText) + "\n\nInstalled in Apps."
                        self.conversations[i].messages[j].createdAppID = app.id
                        let updated = scopedApp != nil || result.artifact.targetAppID != nil
                        let summary = result.visibleText.split(separator: "\n").first.map(String.init) ?? ""
                        // The notice waits for the tests: a change is done when they pass (or Orc gives up on fixing it).
                        self.checkChange(app, title: "\(app.name) \(updated ? "updated" : "created")",
                                         body: summary.isEmpty ? (updated ? "The chat changed the app." : "Open it from the launcher.") : summary,
                                         after: Date(), messageID: reply.id, chatID: chatID)
                    } else {
                        self.conversations[i].messages[j].text = text.isEmpty ? (changes.isEmpty ? "No response was returned. Please try again." : "Noted.") : text
                    }
                } catch {
                    // Keep the reply: a big app takes minutes to generate, and the file lets it be fixed or retried.
                    installFailed = true
                    let saved = Self.saveFailedReply(text)
                    AppLog.error("App install failed: \(error.localizedDescription)" + (saved.map { " (reply saved to \($0.path))" } ?? ""),
                                 source: "chat", app: scopedApp?.logKey)
                    self.error = "Could not install miniapp: \(error.localizedDescription)"
                    self.conversations[i].messages[j].text = "The app could not be installed: \(error.localizedDescription)"
                        + (saved.map { "\n\nThe full reply is saved in \($0.path)." } ?? "")
                }
                if var request = shell?.request {
                    request.folder = scopedApp?.runtimeFolderPath ?? self.directory.path
                    self.conversations[i].messages[j].shell = request
                    if self.conversations[i].messages[j].text.isEmpty || self.conversations[i].messages[j].text == "No response was returned. Please try again." {
                        self.conversations[i].messages[j].text = "I would like to run a command. Check it below."
                    }
                }
                if let call = tool?.call {
                    self.conversations[i].messages[j].toolCall = call
                    if self.conversations[i].messages[j].text.isEmpty || self.conversations[i].messages[j].text == "No response was returned. Please try again." {
                        self.conversations[i].messages[j].text = "Using \(call.tool) in \(call.appName)."
                    }
                    self.runTool(call, messageID: reply.id, chatID: chatID)
                }
                if let command = git?.command {
                    let resolved = ChatGitCommand.resolveTarget(commandTarget: command.targetAppID, scopedApp: scopedApp) { AppStore.shared.miniApp(with: $0) }
                    let messageID = reply.id
                    Task { @MainActor in
                        let note: String
                        switch resolved {
                        case .success(let target): note = await AppVersionControl.shared.execute(command, on: target)
                        case .failure(let error): note = error.message
                        }
                        guard let i = self.conversations.firstIndex(where: { $0.id == chatID }),
                              let j = self.conversations[i].messages.firstIndex(where: { $0.id == messageID }) else { return }
                        let existing = self.conversations[i].messages[j].text
                        self.conversations[i].messages[j].text = (existing.isEmpty ? "" : existing + "\n\n") + note
                        self.save()
                    }
                }
                if self.conversations[i].messages[j].createdAppID == nil, tool == nil, shell == nil {
                    // The chat answered a test report without a new version: the change ends with its tests failing.
                    let lastPrompt = self.conversations[i].messages[..<j].last { $0.isUser }?.text ?? ""
                    if lastPrompt.hasPrefix(AppTestReport.followUpPrefix) {
                        self.settleChange(chatID, failing: AppTestCenter.shared.reports[self.pendingChanges[chatID]?.appID ?? UUID()]?.headline ?? "tests failing")
                    }
                }
                self.noteOutcome(chatID, failed: installFailed)
                self.finish(chatID)
            case .failed(let message):
                self.conversations[i].messages[j].finishedAt = Date()
                self.conversations[i].messages[j].buildFiles = nil
                self.conversations[i].messages[j].buildSize = nil
                self.error = message
                if self.pendingChanges[chatID] != nil, AppTestCenter.shared.fixing.contains(self.pendingChanges[chatID]!.appID) {
                    self.settleChange(chatID, failing: "the fix stopped before it finished")
                }
                if self.conversations[i].messages[j].text.isEmpty {
                    self.conversations[i].messages.remove(at: j)
                }
                self.noteOutcome(chatID, failed: true)
                self.finish(chatID)
            }
        }
        run.session = session
        let appContext: String
        if let scopedApp {
            appContext = "This is a dedicated app conversation. Update this app in place for changes, fixes, or redesigns.\n" + (await AppStore.shared.miniAppBuilderContext(for: scopedApp)) + "\n" + ChatToolCall.instructions(for: [scopedApp], scoped: true)
        } else {
            appContext = "Installed app catalog (reuse targetAppID for updates):\n" + AppStore.shared.allMiniApps.map { "\($0.id.uuidString): \($0.name)" + AppVersionControl.shared.catalogSuffix(for: $0) }.joined(separator: "\n") + "\n" + ChatToolCall.instructions(for: AppStore.shared.allMiniApps, scoped: false)
        }
        // The reply may have been stopped while the app's files were read.
        guard runs[chatID]?.token == run.token else { return }
        let tools = WorkerKind.chatToolsPrompt(engine: engine, webAccess: webAccess || engine == .antigravity, shellProposals: shellEnabled)
        let prompt = [appContext, tools, memoryPrompt, context].filter { !$0.isEmpty }.joined(separator: "\n\n")
        session.start(input: prompt, projectPath: miniApp?.runtimeFolderPath ?? directory.path,
                      worker: engine, model: model, settings: settings, memory: [], chatOnly: true, reasoningEffort: effort, sandbox: "read-only", imagePaths: imagePaths, webAccess: webAccess)
        }
    }

    /// Stops the running reply and sends this queued message now; the other queued messages stay queued.
    func sendQueuedNow(_ index: Int) {
        guard let chatID = selectedID, let queuedText = queued[chatID], queuedText.indices.contains(index) else { return }
        let text = queuedText[index]
        let files = queuedFiles[chatID].flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? []
        queued[chatID]?.remove(at: index)
        if queuedFiles[chatID]?.indices.contains(index) == true { queuedFiles[chatID]?.remove(at: index) }
        let rest = queued[chatID] ?? []
        let restFiles = queuedFiles[chatID] ?? []
        stop(chatID)
        queued[chatID] = rest.isEmpty ? nil : rest
        queuedFiles[chatID] = restFiles.isEmpty ? nil : restFiles
        start(text, files: files, chatID: chatID)
    }

    func removeQueued(_ index: Int) {
        guard let chatID = selectedID, queued[chatID]?.indices.contains(index) == true else { return }
        queued[chatID]?.remove(at: index)
        if queuedFiles[chatID]?.indices.contains(index) == true { queuedFiles[chatID]?.remove(at: index) }
        if queued[chatID]?.isEmpty == true { queued[chatID] = nil; queuedFiles[chatID] = nil }
    }

    /// Stops the selected conversation's reply and drops its queued messages.
    func stop() { if let id = selectedID { stop(id) } }

    func stopAll() { for id in Array(runs.keys) { stop(id) } }

    private func stop(_ chatID: UUID) {
        guard let run = runs[chatID] else { return }
        queued[chatID] = nil
        queuedFiles[chatID] = nil
        runs[chatID] = nil
        run.session?.terminate()
        if let i = conversations.firstIndex(where: { $0.id == chatID }) {
            if conversations[i].messages.last?.text.isEmpty == true { conversations[i].messages.removeLast() }
            if let j = conversations[i].messages.indices.last, !conversations[i].messages[j].isUser {
                conversations[i].messages[j].finishedAt = Date()
            }
        }
        runningIDs.remove(chatID)
        save()
    }

    /// A chat view showing this store came on screen: its replies count as read.
    func viewAppeared() {
        viewers += 1
        unseen.removeAll()
        publishActivity()
    }

    func viewDisappeared() { viewers = max(0, viewers - 1) }

    private func noteOutcome(_ chatID: UUID, failed: Bool) {
        let watching = viewers > 0 && NSApp.isActive
        let name = miniApp?.name ?? conversations.first { $0.id == chatID }?.title ?? "Chat"
        let title = failed ? "\(name) failed" : "\(name) replied"
        let body = failed ? (error ?? "The reply did not finish.") : "The answer is ready."
        if !watching {
            AppNotices.shared.post(title: title, body: body, appID: miniApp?.id, appName: miniApp?.name,
                                   status: failed ? .error : .success)
        } else if AppStore.shared.settings.notificationsEnabled {
            _ = IslandService.shared.notify(title: title, body: body, appID: miniApp?.id, status: failed ? .error : .success)
        }
        guard viewers == 0 else { return }
        unseen[chatID] = failed || unseen[chatID] == true
    }

    /// An app chat's state for its toolbar button: answering, answered unread, or failed unread.
    private func publishActivity() {
        guard let id = miniApp?.id else { return }
        let state: AppChatStatus.State? = !runningIDs.isEmpty ? .running
            : unseen.values.contains(true) ? .failed : unseen.isEmpty ? nil : .replied
        if AppChatStatus.shared.states[id] != state { AppChatStatus.shared.states[id] = state }
    }

    private func finish(_ chatID: UUID) {
        runs[chatID] = nil
        runningIDs.remove(chatID)
        save()
        // Antigravity does not report limits with a reply; ask it for them now that this one has used some.
        if engine == .antigravity { Task { await UsageLimits.shared.refreshAntigravity(force: true) } }
        if let next = queued[chatID]?.first {
            let files = queuedFiles[chatID]?.first ?? []
            queued[chatID]?.removeFirst()
            queuedFiles[chatID]?.removeFirst()
            start(next, files: files, chatID: chatID)
        }
    }

    /// Writes the history off the main thread: reading, merging and rewriting the file would hold up the screen on every send.
    /// One serial queue keeps the writes in order, so the last snapshot is what ends up on disk.
    private static let saveQueue = DispatchQueue(label: "orc.chat.save", qos: .utility)

    private func save() {
        let snapshot = conversations.filter { touched.contains($0.id) && !$0.messages.isEmpty }
        let file = file
        Self.saveQueue.async { [weak self] in
            do {
                var disk = (try? JSONDecoder().decode([LocalConversation].self, from: Data(contentsOf: file))) ?? []
                // An empty chat is only a blank page: it is not history, so it never reaches the file (and old ones are cleared out).
                disk.removeAll { $0.messages.isEmpty }
                for conversation in snapshot {
                    if let k = disk.firstIndex(where: { $0.id == conversation.id }) { disk[k] = conversation }
                    else { disk.insert(conversation, at: 0) }
                }
                try JSONEncoder().encode(disk).write(to: file, options: .atomic)
            } catch {
                DispatchQueue.main.async { self?.error = "Could not save this chat: \(error.localizedDescription)" }
            }
        }
    }
}
