import Foundation

/// Fixed product defaults, deliberately separate from legacy worker preferences.
enum ChatConfiguration {
    static let model = "gpt-6.1-sol"
    struct ModelOption: Identifiable {
        let id: String
        let name: String
        var efforts: [String] = ["low", "medium", "high"]
    }

    static var availableModels: [ModelOption] {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"]
            .map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let url = home.appendingPathComponent("models_cache.json")
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = root["models"] as? [[String: Any]] else {
            return [ModelOption(id: model, name: "GPT-6.1 Sol")]
        }
        var seen = Set<String>()
        let options = models.compactMap { entry -> ModelOption? in
            guard entry["visibility"] as? String == "list",
                  let slug = entry["slug"] as? String, seen.insert(slug).inserted else { return nil }
            let name = (entry["display_name"] as? String ?? slug)
                .replacingOccurrences(of: "-Sol", with: " Sol")
                .replacingOccurrences(of: "-Astra", with: " Astra")
                .replacingOccurrences(of: "-Luna", with: " Luna")
                .replacingOccurrences(of: "-Terra", with: " Terra")
            let efforts = (entry["supported_reasoning_levels"] as? [[String: Any]])?.compactMap { $0["effort"] as? String } ?? ["low", "medium", "high"]
            return ModelOption(id: slug, name: name, efforts: efforts)
        }
        return options.isEmpty ? [ModelOption(id: model, name: "GPT-6.1 Sol")] : options
    }

    static let verifiedOn = "2026-10-15"
    static var executable: String {
        let bundled = "/Applications/Codex.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
        let paths = [bundled, "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/codex" }
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) } ?? bundled
    }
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
}

struct LocalConversation: Codable, Identifiable {
    var id = UUID()
    var title = "New chat"
    var messages: [LocalChatMessage] = []
    var model: String?
    var effort: String?
    var access: String?
}

@MainActor
final class ChatStore: ObservableObject {
    static let shared = ChatStore()
    private static var appSessions: [UUID: ChatStore] = [:]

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
    @Published private(set) var running = false
    @Published private(set) var error: String?
    private var session: ChatReplySession?
    private var generation: UUID?
    private var miniApp: MiniAppDefinition?
    private let directory: URL
    private let file: URL

    let models = ChatConfiguration.availableModels
    var selectedModel: String { current?.model ?? ChatConfiguration.model }
    var selectedModelName: String { models.first { $0.id == selectedModel }?.name ?? selectedModel }

    var reasoningLevels: [String] { models.first { $0.id == selectedModel }?.efforts ?? ["low", "medium", "high"] }
    var effort: String { current?.effort.flatMap { reasoningLevels.contains($0) ? $0 : nil } ?? (reasoningLevels.contains("medium") ? "medium" : reasoningLevels.first ?? "low") }
    var access: String { current?.access ?? "read-only" }

    func configure(effort: String? = nil, access: String? = nil) {
        guard !running, let i = conversations.firstIndex(where: { $0.id == selectedID }) else { return }
        if let effort, reasoningLevels.contains(effort) { conversations[i].effort = effort }
        if let access, ["read-only", "workspace-write", "danger-full-access"].contains(access) { conversations[i].access = access }
        save()
    }

    func feedback(_ messageID: UUID, value: String) {
        guard let i = conversations.firstIndex(where: { $0.id == selectedID }),
              let j = conversations[i].messages.firstIndex(where: { $0.id == messageID }) else { return }
        conversations[i].messages[j].feedback = conversations[i].messages[j].feedback == value ? nil : value
        save()
    }

    func selectModel(_ id: String) {
        guard !running, models.contains(where: { $0.id == id }),
              let index = conversations.firstIndex(where: { $0.id == selectedID }) else { return }
        conversations[index].model = id
        save()
    }

    var current: LocalConversation? { conversations.first { $0.id == selectedID } }

    private init(miniApp: MiniAppDefinition? = nil) {
        self.miniApp = miniApp
        directory = miniApp.map {
            ChatConfiguration.directory.appendingPathComponent("AppSessions", isDirectory: true)
                .appendingPathComponent($0.id.uuidString, isDirectory: true)
        } ?? ChatConfiguration.directory
        file = directory.appendingPathComponent("conversations.json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: file.path) {
                conversations = try JSONDecoder().decode([LocalConversation].self, from: Data(contentsOf: file))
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
        selectedID = conversations.first?.id
        if conversations.isEmpty { newChat() }
        else { save() }
    }

    func newChat() {
        stop()
        if let empty = conversations.first(where: { $0.messages.isEmpty }) {
            selectedID = empty.id
        } else {
            let chat = LocalConversation()
            conversations.insert(chat, at: 0)
            selectedID = chat.id
            save()
        }
    }

    func select(_ id: UUID) {
        stop()
        selectedID = id
    }

    func send(_ text: String, files: [URL] = []) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !running,
              let index = conversations.firstIndex(where: { $0.id == selectedID }) else { return }
        error = nil
        guard FileManager.default.isExecutableFile(atPath: ChatConfiguration.executable) else {
            error = "Install Codex and sign in with ChatGPT, then try again. See Configuration for details."
            return
        }
        let scopedApp = miniApp
        let chatID = conversations[index].id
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
        conversations[index].messages.append(LocalChatMessage(isUser: true, text: input, attachments: files.map(\.lastPathComponent), attachmentPaths: files.map(\.path)))
        let context = conversations[index].messages.suffix(24).map {
            "\($0.isUser ? "User" : "Assistant"):\n\($0.text)"
        }.joined(separator: "\n\n")
        let reply = LocalChatMessage(isUser: false, text: "", startedAt: Date(), model: selectedModel)
        conversations[index].messages.append(reply)
        save()
        running = true
        let token = UUID()
        generation = token
        var settings = AppSettings.defaults
        settings.codexPath = ChatConfiguration.executable
        let session = ChatReplySession { [weak self] event in
            guard let self, self.generation == token,
                  let i = self.conversations.firstIndex(where: { $0.id == chatID }),
                  let j = self.conversations[i].messages.firstIndex(where: { $0.id == reply.id }) else { return }
            switch event {
            case .started: break
            case .updated(let text):
                let visible = text.components(separatedBy: ChatMiniAppArtifact.marker).first ?? text
                self.conversations[i].messages[j].text = visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Building miniapp…" : visible
            case .completed(let text):
                self.conversations[i].messages[j].finishedAt = Date()
                do {
                    if let result = try ChatMiniAppArtifact.extract(from: text) {
                        let app = try AppStore.shared.installChatMiniApp(result.artifact, scopedApp: scopedApp)
                        self.conversations[i].messages[j].text = (result.visibleText.isEmpty ? "Installed \(app.name)." : result.visibleText) + "\n\nInstalled in Apps."
                        self.conversations[i].messages[j].createdAppID = app.id
                    } else {
                        self.conversations[i].messages[j].text = text.isEmpty ? "No response was returned. Please try again." : text
                    }
                } catch {
                    self.error = "Could not install miniapp: \(error.localizedDescription)"
                    self.conversations[i].messages[j].text = "The app could not be installed. Ask me to regenerate it."
                }
                self.finish()
            case .failed(let message):
                self.conversations[i].messages[j].finishedAt = Date()
                self.error = message
                if self.conversations[i].messages[j].text.isEmpty {
                    self.conversations[i].messages.remove(at: j)
                }
                self.finish()
            }
        }
        self.session = session
        let appContext: String
        if let scopedApp {
            appContext = "This is a dedicated app conversation. Update this app in place for changes, fixes, or redesigns.\n" + AppStore.shared.miniAppBuilderContext(for: scopedApp)
        } else {
            appContext = "Installed app catalog (reuse targetAppID for updates):\n" + AppStore.shared.allMiniApps.map { "\($0.id.uuidString): \($0.name)" }.joined(separator: "\n")
        }
        session.start(input: appContext + "\n" + context, projectPath: miniApp?.runtimeFolderPath ?? directory.path,
                      worker: .codex, model: selectedModel, settings: settings, memory: [], chatOnly: true, reasoningEffort: effort, sandbox: access, imagePaths: imagePaths)
    }

    func stop() {
        guard running else { return }
        generation = nil
        session?.terminate()
        if let i = conversations.firstIndex(where: { $0.id == selectedID }),
           conversations[i].messages.last?.text.isEmpty == true {
            conversations[i].messages.removeLast()
        }
        if let i = conversations.firstIndex(where: { $0.id == selectedID }), let j = conversations[i].messages.indices.last,
           !conversations[i].messages[j].isUser {
            conversations[i].messages[j].finishedAt = Date()
        }
        finish()
    }

    private func finish() {
        running = false
        generation = nil
        session = nil
        save()
    }

    private func save() {
        do { try JSONEncoder().encode(conversations).write(to: file, options: .atomic) }
        catch { self.error = "Could not save this chat: \(error.localizedDescription)" }
    }
}
