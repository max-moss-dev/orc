import Foundation

/// Each mini app folder is its own git repository, separate from the Orc source tree.
/// This tracks what the agent changed, records versions and watches the app's GitHub remote.
struct AppFileChange: Identifiable, Equatable {
    var id: String { path }
    let status: String
    let path: String
}

struct AppVersion: Identifiable, Equatable {
    var id: String { sha }
    let sha: String
    let number: Int
    let subject: String
    let date: Date?
}

struct AppRepoState: Equatable {
    var branch = "main"
    var changes: [AppFileChange] = []
    var versions: [AppVersion] = []
    var remoteURL: String?
    var hasUpstream = false
    var ahead = 0
    var behind = 0
    var latestRemoteSubject: String?
    var busy = false
    var error: String?
    var lastChecked: Date?

    var versionLabel: String { versions.first.map { "v\($0.number)" } ?? "v0" }
    var hasChanges: Bool { !changes.isEmpty }
    var updateAvailable: Bool { behind > 0 }
}

struct GitFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
final class AppVersionControl: ObservableObject {
    static let shared = AppVersionControl()

    @Published private(set) var states: [UUID: AppRepoState] = [:]
    private var folders: [UUID: URL] = [:]
    private var names: [UUID: String] = [:]
    private var notifiedRemote: [UUID: String] = [:]
    private var monitor: Timer?
    private var tick = 0

    func state(for app: MiniAppDefinition) -> AppRepoState { states[app.id] ?? AppRepoState() }

    private func update(_ id: UUID, _ change: (inout AppRepoState) -> Void) {
        var state = states[id] ?? AppRepoState()
        change(&state)
        states[id] = state
    }

    // MARK: Monitoring

    /// Looks at every app's working tree each minute and fetches remotes every five minutes.
    func startMonitoring(apps: @escaping @MainActor () -> [MiniAppDefinition], reload: @escaping @MainActor () -> Void) {
        guard monitor == nil else { return }
        self.reload = reload
        let poll: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.tick += 1
            let fetch = self.tick % 5 == 1
            for app in apps() where app.runtimeFolderPath != nil {
                Task { await self.refresh(app, fetchRemote: fetch) }
            }
        }
        poll()
        monitor = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in Task { @MainActor in poll() } }
    }

    private var reload: (@MainActor () -> Void)?

    // MARK: Chat

    /// Runs a git request from chat and returns a one-line result for the transcript.
    func execute(_ command: ChatGitCommand, on app: MiniAppDefinition) async -> String {
        guard app.runtimeFolderPath != nil else { return "\(app.name) has no app folder, so it cannot be versioned." }
        await refresh(app)
        func failure() -> String? { states[app.id]?.error.map { "Git failed: \($0)" } }
        func commitStep() async -> String? {
            let state = self.state(for: app)
            guard state.hasChanges else { return nil }
            let text = (command.message?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                ?? AppVersionControlView.suggestedMessage(state.changes)
            await commit(app, message: text)
            return failure()
        }
        switch command.action {
        case "commit":
            guard state(for: app).hasChanges else { return "Nothing to commit in \(app.name)." }
            if let error = await commitStep() { return error }
            let version = state(for: app)
            return "Committed \(version.versionLabel): \(version.versions.first?.subject ?? "")"
        case "push", "commit_and_push":
            var parts: [String] = []
            if command.action == "commit_and_push" {
                let hadChanges = state(for: app).hasChanges
                if let error = await commitStep() { return error }
                if hadChanges, let subject = state(for: app).versions.first?.subject {
                    parts.append("Committed \(state(for: app).versionLabel): \(subject)")
                }
            }
            guard state(for: app).remoteURL != nil else {
                return (parts + ["\(app.name) has no GitHub repository yet. Ask me to create one, or use the branch button."]).joined(separator: "\n")
            }
            await push(app)
            if let error = failure() { return (parts + [error]).joined(separator: "\n") }
            return (parts + ["Pushed \(state(for: app).versionLabel) to GitHub."]).joined(separator: "\n")
        case "pull":
            await pull(app)
            return failure() ?? "Pulled the latest version of \(app.name)."
        case "create_repo":
            guard GitHubAccountService.shared.isConnected else { return "Connect your GitHub account in Configuration first." }
            await createGitHubRepository(app, isPrivate: command.private ?? true)
            return failure() ?? "Created the GitHub repository and pushed \(state(for: app).versionLabel)."
        default:
            return "Unknown git action."
        }
    }

    /// Facts for the agent so it can answer "what changed" and choose a commit message.
    func promptSummary(for app: MiniAppDefinition) -> String {
        guard let state = states[app.id] else { return "" }
        var text = "Git: version \(state.versionLabel) on \(state.branch). Remote: \(state.remoteURL ?? "none")."
        if state.updateAvailable { text += " \(state.behind) newer commit(s) on GitHub." }
        if state.ahead > 0 { text += " \(state.ahead) commit(s) not pushed." }
        if state.changes.isEmpty { text += " No uncommitted changes.\n" }
        else { text += " Uncommitted: " + state.changes.prefix(30).map { "\($0.status) \($0.path)" }.joined(separator: ", ") + ".\n" }
        return text
    }

    func catalogSuffix(for app: MiniAppDefinition) -> String {
        guard let state = states[app.id] else { return "" }
        return " [\(state.versionLabel), \(state.changes.count) uncommitted, GitHub: \(state.remoteURL == nil ? "no" : "yes")]"
    }

    // MARK: Refresh

    func refresh(_ app: MiniAppDefinition, fetchRemote: Bool = false) async {
        guard let path = app.runtimeFolderPath else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        folders[app.id] = folder
        names[app.id] = app.name
        guard !(states[app.id]?.busy ?? false) else { return }
        let token = GitHubAccountService.shared.token
        let snapshot = await Task.detached { () -> Result<AppRepoState, Error> in
            do {
                try Self.ensureRepository(folder)
                var state = AppRepoState()
                state.branch = (try? Self.git(["rev-parse", "--abbrev-ref", "HEAD"], in: folder)) ?? "main"
                state.changes = Self.parseStatus(try Self.git(["status", "--porcelain", "-uall"], in: folder))
                state.remoteURL = try? Self.git(["remote", "get-url", "origin"], in: folder)
                if state.remoteURL != nil {
                    if fetchRemote { _ = try? Self.git(["fetch", "origin"], in: folder, token: token) }
                    if let counts = try? Self.git(["rev-list", "--left-right", "--count", "HEAD...@{u}"], in: folder) {
                        let parts = counts.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
                        if parts.count == 2 { state.hasUpstream = true; state.ahead = parts[0]; state.behind = parts[1] }
                    }
                    if state.behind > 0 { state.latestRemoteSubject = try? Self.git(["log", "-1", "--format=%s", "@{u}"], in: folder) }
                }
                state.versions = Self.versions(in: folder)
                return .success(state)
            } catch { return .failure(error) }
        }.value
        update(app.id) { state in
            switch snapshot {
            case .success(let fresh):
                let (busy, error) = (state.busy, state.error)
                state = fresh
                state.busy = busy
                state.error = error
                state.lastChecked = Date()
            case .failure(let error):
                state.error = error.localizedDescription
            }
        }
        notifyAboutRemoteUpdate(app)
    }

    private func notifyAboutRemoteUpdate(_ app: MiniAppDefinition) {
        guard let state = states[app.id], state.updateAvailable else { return }
        let marker = "\(state.behind):\(state.latestRemoteSubject ?? "")"
        guard notifiedRemote[app.id] != marker else { return }
        notifiedRemote[app.id] = marker
        NotificationService.shared.send(title: "\(app.name): new version available",
                                        body: state.latestRemoteSubject ?? "\(state.behind) new commit(s) on GitHub.", enabled: true)
    }

    // MARK: Actions

    func commit(_ app: MiniAppDefinition, message: String) async {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        await perform(app, success: nil) { folder, _ in
            guard !text.isEmpty else { throw GitFailure(message: "Write a short description of the change.") }
            try Self.commitScanned(in: folder, message: text)
        }
    }

    func push(_ app: MiniAppDefinition) async {
        await perform(app, success: nil) { folder, token in
            guard token != nil else { throw GitHubError.notConnected }
            try Self.pushScanned(in: folder, token: token)
        }
    }

    func pull(_ app: MiniAppDefinition) async {
        await perform(app, success: { [weak self] in self?.reload?() }) { folder, token in
            _ = try Self.git(["pull", "--ff-only"], in: folder, token: token)
        }
    }

    func checkForUpdates(_ app: MiniAppDefinition) async {
        await refresh(app, fetchRemote: true)
    }

    func linkRemote(_ app: MiniAppDefinition, url: String) async {
        let remote = url.trimmingCharacters(in: .whitespacesAndNewlines)
        await perform(app, success: nil) { folder, token in
            guard remote.hasPrefix("https://") || remote.hasPrefix("git@") else {
                throw GitFailure(message: "Use an https:// or git@ repository URL.")
            }
            if (try? Self.git(["remote", "get-url", "origin"], in: folder)) != nil {
                _ = try Self.git(["remote", "set-url", "origin", remote], in: folder)
            } else {
                _ = try Self.git(["remote", "add", "origin", remote], in: folder)
            }
            _ = try Self.git(["fetch", "origin"], in: folder, token: token)
        }
    }

    func createGitHubRepository(_ app: MiniAppDefinition, isPrivate: Bool) async {
        update(app.id) { $0.busy = true; $0.error = nil }
        do {
            let slug = Self.slug(app.name)
            let created = try await GitHubAccountService.shared.createRepository(name: slug, details: app.details, isPrivate: isPrivate)
            update(app.id) { $0.busy = false }
            await linkRemote(app, url: created.cloneURL)
            if states[app.id]?.error == nil { await push(app) }
        } catch {
            update(app.id) { $0.busy = false; $0.error = error.localizedDescription }
        }
    }

    private func perform(_ app: MiniAppDefinition, success: (@MainActor () -> Void)?,
                         _ work: @escaping @Sendable (URL, String?) throws -> Void) async {
        guard let path = app.runtimeFolderPath else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let token = GitHubAccountService.shared.token
        update(app.id) { $0.busy = true; $0.error = nil }
        let failure = await Task.detached { () -> String? in
            do { try work(folder, token); return nil }
            catch { return error.localizedDescription }
        }.value
        update(app.id) { $0.busy = false; $0.error = failure }
        if failure == nil { success?() }
        await refresh(app)
    }

    // MARK: git

    /// Stages everything and commits, unless the staged diff looks like it contains secrets. Then nothing stays staged.
    nonisolated static func commitScanned(in folder: URL, message: String) throws {
        _ = try git(["add", "-A"], in: folder)
        let diff = try git(["-c", "core.quotepath=false", "diff", "--cached", "--no-color", "--no-ext-diff", "--no-renames", "-U0"], in: folder)
        let findings = SecretScanner.scan(diff: diff)
        guard findings.isEmpty else {
            _ = try? git(["reset", "-q"], in: folder)
            throw GitFailure(message: SecretScanner.message(for: findings, action: "commit"))
        }
        _ = try git(identityArguments(in: folder) + ["commit", "-m", message], in: folder)
    }

    /// Pushes HEAD after scanning what the remote does not have yet (the whole tree when there is no upstream).
    nonisolated static func pushScanned(in folder: URL, token: String?) throws {
        let base = (try? git(["rev-parse", "--verify", "-q", "@{u}"], in: folder)).flatMap { $0.isEmpty ? nil : "@{u}" }
            ?? "4b825dc642cb6eb9a060e54bf8d69288fbee4904" // the empty tree
        let diff = try git(["-c", "core.quotepath=false", "diff", "--no-color", "--no-ext-diff", "--no-renames", "-U0", base, "HEAD"], in: folder)
        let findings = SecretScanner.scan(diff: diff)
        guard findings.isEmpty else { throw GitFailure(message: SecretScanner.message(for: findings, action: "push")) }
        _ = try git(["push", "-u", "origin", "HEAD"], in: folder, token: token)
    }

    nonisolated private static func slug(_ name: String) -> String {
        let lowered = name.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        let collapsed = lowered.split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return collapsed.isEmpty ? "orc-app" : "orc-" + collapsed
    }

    nonisolated private static func ensureRepository(_ folder: URL) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else { throw GitFailure(message: "The app folder is missing.") }
        if !manager.fileExists(atPath: folder.appendingPathComponent(".git").path) {
            _ = try git(["init", "-b", "main"], in: folder)
        }
        let ignore = folder.appendingPathComponent(".gitignore")
        if !manager.fileExists(atPath: ignore.path) {
            try "node_modules/\n.DS_Store\n.staging-*/\n__pycache__/\n".write(to: ignore, atomically: true, encoding: .utf8)
        }
        // A baseline commit makes everything the agent changes later show up as a diff.
        if (try? git(["rev-parse", "--verify", "HEAD"], in: folder)) == nil {
            _ = try git(["add", "-A"], in: folder)
            _ = try git(identityArguments(in: folder) + ["commit", "-m", "Initial version"], in: folder)
        }
    }

    nonisolated static func identityArguments(in folder: URL) -> [String] {
        let name = (try? git(["config", "user.name"], in: folder)) ?? ""
        let email = (try? git(["config", "user.email"], in: folder)) ?? ""
        var arguments: [String] = []
        if name.isEmpty { arguments += ["-c", "user.name=Orc"] }
        if email.isEmpty { arguments += ["-c", "user.email=orc@localhost"] }
        return arguments
    }

    nonisolated private static func parseStatus(_ output: String) -> [AppFileChange] {
        output.split(separator: "\n").compactMap { line in
            guard line.count > 3 else { return nil }
            let status = line.prefix(2).trimmingCharacters(in: .whitespaces)
            return AppFileChange(status: status == "??" ? "new" : (status.hasPrefix("D") ? "deleted" : "modified"),
                                 path: String(line.dropFirst(3)))
        }
    }

    nonisolated private static func versions(in folder: URL) -> [AppVersion] {
        guard let total = (try? git(["rev-list", "--count", "HEAD"], in: folder)).flatMap({ Int($0) }),
              let log = try? git(["log", "-30", "--format=%H%x1f%s%x1f%aI"], in: folder) else { return [] }
        let formatter = ISO8601DateFormatter()
        return log.split(separator: "\n").enumerated().compactMap { index, line in
            let fields = line.components(separatedBy: "\u{1f}")
            guard fields.count == 3 else { return nil }
            return AppVersion(sha: fields[0], number: total - index, subject: fields[1], date: formatter.date(from: fields[2]))
        }
    }

    /// Runs git in `folder`. The token is passed as a one-off header for github.com and never written to the remote URL.
    nonisolated static func git(_ arguments: [String], in folder: URL, token: String? = nil) throws -> String {
        var full = ["-C", folder.path]
        if let token, !token.isEmpty {
            let credentials = Data("x-access-token:\(token)".utf8).base64EncodedString()
            full += ["-c", "http.https://github.com/.extraheader=AUTHORIZATION: basic \(credentials)"]
        }
        full += arguments
        let process = Process()
        let output = Pipe()
        let errorFile = FileManager.default.temporaryDirectory.appendingPathComponent("orc-git-\(UUID().uuidString).err")
        FileManager.default.createFile(atPath: errorFile.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: errorFile) }
        let errorHandle = try FileHandle(forWritingTo: errorFile)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = full
        process.environment = ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"]) { _, new in new }
        process.standardOutput = output
        process.standardError = errorHandle
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try? errorHandle.close()
        guard process.terminationStatus == 0 else {
            var message = (try? String(contentsOf: errorFile, encoding: .utf8)) ?? ""
            if let token { message = message.replacingOccurrences(of: token, with: "•••") }
            message = message.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitFailure(message: message.isEmpty ? "git \(arguments.first ?? "") failed." : message)
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
