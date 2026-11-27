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

struct DeletedVersion: Equatable {
    let number: Int
    let subject: String
    /// The history before the delete, and where the history ended after it.
    let backupSHA: String
    let headSHA: String
    let backupRef: String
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
    var writingMessage = false
    var error: String?
    /// Something worth saying that did not stop the action, such as the AI message falling back to the default.
    var notice: String?
    /// Orc's discard stashes still held in the repository.
    var discardedCount = 0
    /// Set when changes were just discarded in this session, so the banner can offer to undo it.
    var recentDiscard = false
    /// The version deleted last, while the history still ends where the delete left it, so the panel can offer to undo it.
    var deletedVersion: DeletedVersion?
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
    func startMonitoring(apps: @escaping @MainActor () -> [MiniAppDefinition], reload: @escaping @MainActor (MiniAppDefinition) -> Void) {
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

    private var reload: (@MainActor (MiniAppDefinition) -> Void)?

    // MARK: Chat

    /// Runs a git request from chat and returns a one-line result for the transcript.
    func execute(_ command: ChatGitCommand, on app: MiniAppDefinition) async -> String {
        guard !app.isBundledLibrary else { return "\(app.name) is versioned with Orc." }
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
        // Git setup and polling must leave signed bundle resources untouched.
        guard !app.isBundledLibrary, let path = app.runtimeFolderPath else { return }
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
                state.changes = Self.parseStatus(try Self.git(["status", "--porcelain", "-z", "--no-renames", "-uall"], in: folder, trimmed: false))
                Self.pruneDiscardStashes(in: folder, now: Date())
                state.discardedCount = Self.discardStashes(in: folder).count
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
                let kept = state
                state = fresh
                state.busy = kept.busy
                state.writingMessage = kept.writingMessage
                state.error = kept.error
                state.notice = kept.notice
                state.recentDiscard = kept.recentDiscard && fresh.discardedCount > 0
                state.deletedVersion = kept.deletedVersion.flatMap { $0.headSHA == fresh.versions.first?.sha ? $0 : nil }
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

    /// Commits with the typed message. When it is empty the Chat engine writes one (if enabled in Settings), else a default one is used.
    func saveVersion(_ app: MiniAppDefinition, message typed: String) async {
        guard !app.isBundledLibrary else { return }
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.isEmpty else { return await commit(app, message: text) }
        let fallback = AppVersionControlView.suggestedMessage(state(for: app).changes)
        guard AppStore.shared.settings.aiCommitMessages ?? true, let path = app.runtimeFolderPath else {
            return await commit(app, message: fallback)
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let settings = AppStore.shared.settings
        update(app.id) { $0.busy = true; $0.writingMessage = true; $0.error = nil; $0.notice = nil }
        let staged = await Task.detached { () -> Result<StagedChanges, Error> in
            Result { try Self.stagedChanges(in: folder) }
        }.value
        var message = fallback
        var notice: String?
        switch staged {
        case .failure(let error):
            update(app.id) { $0.busy = false; $0.writingMessage = false; $0.error = error.localizedDescription }
            return
        case .success(let changes):
            do {
                message = try await CommitMessageGenerator.generate(stat: changes.stat, diff: changes.diff, recentSubjects: changes.subjects) {
                    try await CommitMessageEngine.complete(prompt: $0, folder: folder, settings: settings)
                }
            } catch {
                let engine = WorkerKind.chatEngine(chosen: settings.chatWorker) { $0.chatExecutable != nil }
                notice = "\(engine.chatName) could not write the commit message (\(error.localizedDescription)). Used \"\(fallback)\"."
            }
        }
        update(app.id) { $0.writingMessage = false }
        await commit(app, message: message)
        update(app.id) { $0.notice = notice }
    }

    func commit(_ app: MiniAppDefinition, message: String) async {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        await perform(app, success: { [weak self] in self?.update(app.id) { $0.recentDiscard = false } }) { folder, _ in
            guard !text.isEmpty else { throw GitFailure(message: "Write a short description of the change.") }
            try Self.commitScanned(in: folder, message: text)
        }
    }

    /// Moves the changes (all, or one file) into a stash so nothing is lost, then reloads the app.
    func discard(_ app: MiniAppDefinition, path: String? = nil) async {
        guard !state(for: app).busy else { return }
        await perform(app, success: { [weak self] in
            self?.update(app.id) { $0.recentDiscard = true }
            self?.reload?(app)
        }) { folder, _ in
            try Self.discardChanges(in: folder, paths: path.map { [$0] })
        }
    }

    /// Hides the undo-discard banner. The discarded changes stay in the stash.
    func dismissDiscard(_ app: MiniAppDefinition) { update(app.id) { $0.recentDiscard = false } }

    /// Brings back the newest discarded changes. A conflict or a changed file keeps the stash and reports why.
    func undoDiscard(_ app: MiniAppDefinition) async {
        guard !state(for: app).busy else { return }
        await perform(app, success: { [weak self] in
            self?.update(app.id) { $0.recentDiscard = false }
            self?.reload?(app)
        }) { folder, _ in
            try Self.restoreNewestDiscard(in: folder)
        }
    }

    /// Brings the app back to an earlier version as a new version on top, so later history stays and can be pushed.
    func restore(_ app: MiniAppDefinition, to version: AppVersion) async {
        guard !state(for: app).busy else { return }
        await perform(app, success: { [weak self] in self?.reload?(app) }) { folder, _ in
            try Self.restoreVersion(in: folder, sha: version.sha, message: "Restore v\(version.number): \(version.subject)")
        }
    }

    /// Removes one version from the history. Later versions stay; a backup ref keeps the old history reachable.
    func deleteVersion(_ app: MiniAppDefinition, _ version: AppVersion) async {
        guard !state(for: app).busy else { return }
        final class Box: @unchecked Sendable { var backup: (sha: String, ref: String, head: String)? }
        let box = Box()
        await perform(app, success: { [weak self] in
            if let backup = box.backup {
                self?.update(app.id) { $0.deletedVersion = DeletedVersion(number: version.number, subject: version.subject, backupSHA: backup.sha, headSHA: backup.head, backupRef: backup.ref) }
            }
            self?.reload?(app)
        }) { folder, _ in
            box.backup = try Self.deleteVersion(in: folder, sha: version.sha)
        }
    }

    /// Puts the history back as it was before the last delete. Refused when anything was saved since.
    func undoDeleteVersion(_ app: MiniAppDefinition) async {
        guard !state(for: app).busy, let deleted = state(for: app).deletedVersion else { return }
        await perform(app, success: { [weak self] in
            self?.update(app.id) { $0.deletedVersion = nil }
            self?.reload?(app)
        }) { folder, _ in
            try Self.undoDelete(in: folder, deleted: deleted)
        }
    }

    /// Changes a version's message. The versions after it are recreated on top of it, with their own files and messages.
    func renameVersion(_ app: MiniAppDefinition, _ version: AppVersion, to message: String) async {
        guard !state(for: app).busy else { return }
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        await perform(app, success: nil) { folder, _ in
            guard !text.isEmpty else { throw GitFailure(message: "Write a short description of the version.") }
            try Self.renameVersion(in: folder, sha: version.sha, message: text)
        }
    }

    /// The text diff of one unsaved change against the last saved version.
    func diff(for change: AppFileChange, in app: MiniAppDefinition) async -> String {
        guard let path = app.runtimeFolderPath else { return "" }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        return await Task.detached { Self.diffText(for: change, in: folder) }.value
    }

    func push(_ app: MiniAppDefinition) async {
        await perform(app, success: nil) { folder, token in
            guard token != nil else { throw GitHubError.notConnected }
            try Self.pushScanned(in: folder, token: token)
        }
    }

    func pull(_ app: MiniAppDefinition) async {
        await perform(app, success: { [weak self] in self?.reload?(app) }) { folder, token in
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
        guard !app.isBundledLibrary else { return }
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
        guard !app.isBundledLibrary, let path = app.runtimeFolderPath else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let token = GitHubAccountService.shared.token
        update(app.id) { $0.busy = true; $0.error = nil; $0.notice = nil }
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
        try stageAndScan(in: folder)
        _ = try git(identityArguments(in: folder) + ["commit", "-m", message], in: folder)
    }

    struct StagedChanges {
        let stat: String
        let diff: String
        let subjects: [String]
    }

    /// What the commit message writer sees: the staged changes, only after the secret scan passed.
    nonisolated static func stagedChanges(in folder: URL) throws -> StagedChanges {
        try stageAndScan(in: folder)
        let options = ["-c", "core.quotepath=false", "diff", "--cached", "--no-color", "--no-renames"]
        return StagedChanges(
            stat: try git(options + ["--stat", "--stat-width=120"], in: folder),
            diff: try git(options + ["--no-ext-diff", "-U1"], in: folder),
            subjects: ((try? git(["log", "-5", "--format=%s"], in: folder)) ?? "").split(separator: "\n").map(String.init)
        )
    }

    nonisolated private static func stageAndScan(in folder: URL) throws {
        _ = try git(["add", "-A"], in: folder)
        let diff = try git(["-c", "core.quotepath=false", "diff", "--cached", "--no-color", "--no-ext-diff", "--no-renames", "-U0"], in: folder)
        let findings = SecretScanner.scan(diff: diff)
        guard findings.isEmpty else {
            _ = try? git(["reset", "-q"], in: folder)
            throw GitFailure(message: SecretScanner.message(for: findings, action: "commit"))
        }
    }

    // MARK: Discard and undo

    nonisolated static let discardMarker = "Orc discarded changes"
    nonisolated static let discardRetention: TimeInterval = 30 * 24 * 3600

    struct DiscardStash: Equatable {
        let ref: String
        let message: String
        let date: Date?
    }

    /// Stashes the changes (untracked files included) under a message Orc can find again. `paths` limits it to those files.
    nonisolated static func discardChanges(in folder: URL, paths: [String]?, now: Date = Date()) throws {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let before = try? git(["rev-parse", "-q", "--verify", "refs/stash"], in: folder)
        var arguments = identityArguments(in: folder) + ["stash", "push", "-u", "-m", "\(discardMarker) \(formatter.string(from: now))"]
        // Literal pathspecs keep names like "new [1].txt" from being read as globs; with no pathspec they would hide untracked files.
        if let paths { arguments = ["--literal-pathspecs"] + arguments + ["--"] + paths }
        _ = try git(arguments, in: folder)
        guard (try? git(["rev-parse", "-q", "--verify", "refs/stash"], in: folder)) != before else {
            throw GitFailure(message: "There was nothing to discard.")
        }
    }

    /// Orc's discard stashes, newest first.
    nonisolated static func discardStashes(in folder: URL) -> [DiscardStash] {
        guard let list = try? git(["stash", "list", "--format=%gd%x1f%gs%x1f%cI"], in: folder) else { return [] }
        let formatter = ISO8601DateFormatter()
        return list.split(separator: "\n").compactMap { line in
            let fields = line.components(separatedBy: "\u{1f}")
            guard fields.count == 3, fields[1].contains(discardMarker) else { return nil }
            return DiscardStash(ref: fields[0], message: fields[1], date: formatter.date(from: fields[2]))
        }
    }

    /// Drops Orc discard stashes older than 30 days (highest index first, so the other refs stay valid).
    nonisolated static func pruneDiscardStashes(in folder: URL, now: Date) {
        for stash in discardStashes(in: folder).reversed() where stash.date.map({ now.timeIntervalSince($0) > discardRetention }) ?? false {
            _ = try? git(["stash", "drop", "-q", stash.ref], in: folder)
        }
    }

    /// Pops the newest Orc discard stash. It refuses when a file in it changed since, and keeps the stash when the pop fails.
    nonisolated static func restoreNewestDiscard(in folder: URL) throws {
        guard let stash = discardStashes(in: folder).first else {
            throw GitFailure(message: "There are no discarded changes to restore.")
        }
        let stashed = try git(["-c", "core.quotepath=false", "stash", "show", "--include-untracked", "--name-only", "-z", stash.ref], in: folder, trimmed: false)
            .split(separator: "\0").map(String.init)
        let current = Set(parseStatus(try git(["status", "--porcelain", "-z", "--no-renames", "-uall"], in: folder, trimmed: false)).map(\.path))
        let changed = stashed.filter(current.contains)
        guard changed.isEmpty else {
            throw GitFailure(message: "Cannot restore: \(changed.prefix(3).joined(separator: ", "))\(changed.count > 3 ? " and \(changed.count - 3) more" : "") changed since you discarded it. The discarded changes are kept in the stash (\(stash.ref)).")
        }
        do {
            _ = try git(identityArguments(in: folder) + ["stash", "pop", "--quiet", stash.ref], in: folder)
        } catch {
            let kept = discardStashes(in: folder).contains { $0.message == stash.message }
            throw GitFailure(message: "Could not restore the discarded changes: \(error.localizedDescription)" + (kept ? " They are kept in the stash (\(stash.ref))." : ""))
        }
    }

    /// Pushes HEAD after scanning what the remote does not have yet (the whole tree when there is no upstream).
    /// Makes the working tree match `sha` (files added since are removed) and commits that as a new version.
    /// Refuses while there are uncommitted changes, so nothing unsaved is overwritten.
    nonisolated static func restoreVersion(in folder: URL, sha: String, message: String) throws {
        let dirty = try git(["status", "--porcelain", "-uall"], in: folder)
        guard dirty.isEmpty else {
            throw GitFailure(message: "Save or discard the current changes before restoring a version.")
        }
        guard (try? git(["cat-file", "-e", sha + "^{commit}"], in: folder)) != nil else {
            throw GitFailure(message: "That version is not in this app's history.")
        }
        _ = try git(["restore", "--source=\(sha)", "--staged", "--worktree", "--", ":/"], in: folder)
        guard !(try git(["status", "--porcelain", "-uall"], in: folder)).isEmpty else {
            throw GitFailure(message: "The app already matches that version.")
        }
        try commitScanned(in: folder, message: message)
    }

    /// Drops `sha` from the current branch with `rebase --onto sha^ sha`. Refuses the first version, versions already on GitHub
    /// (that would need a force push) and a dirty tree. A conflict aborts the rebase and leaves the history untouched.
    @discardableResult
    nonisolated static func deleteVersion(in folder: URL, sha: String) throws -> (sha: String, ref: String, head: String) {
        guard try git(["status", "--porcelain", "-uall"], in: folder).isEmpty else {
            throw GitFailure(message: "Save or discard the current changes before deleting a version.")
        }
        guard (try? git(["rev-parse", "--verify", "-q", sha + "^"], in: folder)) != nil else {
            throw GitFailure(message: "The first version cannot be deleted.")
        }
        if (try? git(["rev-parse", "--verify", "-q", "@{u}"], in: folder)) != nil,
           (try? git(["merge-base", "--is-ancestor", sha, "@{u}"], in: folder)) != nil {
            throw GitFailure(message: "This version is already on GitHub, so it cannot be deleted from here.")
        }
        guard (try? git(["merge-base", "--is-ancestor", sha, "HEAD"], in: folder)) != nil else {
            throw GitFailure(message: "That version is not in this app's history.")
        }
        let stamp = String(Int(Date().timeIntervalSince1970))
        let ref = "refs/orc-backup/\(stamp)"
        _ = try git(["update-ref", ref, "HEAD"], in: folder)
        let before = try git(["rev-parse", "HEAD"], in: folder)
        do {
            // A later version that only repeated this one's change becomes empty; it is still a version, so it stays.
            _ = try git(identityArguments(in: folder) + ["rebase", "--empty=keep", "--onto", sha + "^", sha], in: folder)
        } catch {
            _ = try? git(["rebase", "--abort"], in: folder)
            throw GitFailure(message: "Could not delete this version because later versions depend on it: \(error.localizedDescription)")
        }
        return (before, ref, try git(["rev-parse", "HEAD"], in: folder))
    }

    /// Resets the branch to the history `deleted` was taken from. Only while nothing was saved or changed since the delete.
    nonisolated static func undoDelete(in folder: URL, deleted: DeletedVersion) throws {
        guard try git(["status", "--porcelain", "-uall"], in: folder).isEmpty else {
            throw GitFailure(message: "Save or discard the current changes before undoing the delete.")
        }
        guard try git(["rev-parse", "HEAD"], in: folder) == deleted.headSHA else {
            throw GitFailure(message: "The history changed after the delete, so it cannot be undone.")
        }
        _ = try git(["reset", "--hard", deleted.backupSHA], in: folder)
        _ = try? git(["update-ref", "-d", deleted.backupRef], in: folder)
    }

    /// Rewords `sha` by recreating it and every later version with `git commit-tree`: same files, same authors and dates,
    /// only the one message differs. Refuses versions already on GitHub (a force push would be needed) and merges.
    /// A backup ref keeps the old history reachable. Uncommitted changes are not touched.
    nonisolated static func renameVersion(in folder: URL, sha: String, message: String) throws {
        guard (try? git(["merge-base", "--is-ancestor", sha, "HEAD"], in: folder)) != nil else {
            throw GitFailure(message: "That version is not in this app's history.")
        }
        if (try? git(["rev-parse", "--verify", "-q", "@{u}"], in: folder)) != nil,
           (try? git(["merge-base", "--is-ancestor", sha, "@{u}"], in: folder)) != nil {
            throw GitFailure(message: "This version is already on GitHub, so it cannot be renamed from here.")
        }
        let branch = try git(["symbolic-ref", "--quiet", "HEAD"], in: folder)
        let hasParent = (try? git(["rev-parse", "--verify", "-q", sha + "^"], in: folder)) != nil
        let chain = try git(["rev-list", "--reverse", "--parents", hasParent ? "\(sha)^..HEAD" : "HEAD"], in: folder)
            .split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        guard chain.first?.first == sha, chain.allSatisfy({ $0.count <= 2 }) else {
            throw GitFailure(message: "Versions with merges cannot be renamed from here.")
        }
        let stamp = String(Int(Date().timeIntervalSince1970))
        _ = try git(["update-ref", "refs/orc-backup/\(stamp)", "HEAD"], in: folder)
        // The renamed version keeps its original parent; the first version has none.
        var parent: String? = hasParent ? try git(["rev-parse", sha + "^"], in: folder) : nil
        for entry in chain {
            let commit = entry[0]
            let info = try git(["log", "-1", "--format=%an%x1f%ae%x1f%aI%x1f%cn%x1f%ce%x1f%cI", commit], in: folder).components(separatedBy: "\u{1f}")
            guard info.count == 6 else { throw GitFailure(message: "Could not read the version history.") }
            let text = commit == sha ? message : try git(["log", "-1", "--format=%B", commit], in: folder)
            var arguments = ["-c", "commit.gpgsign=false", "commit-tree", "\(commit)^{tree}", "-m", text]
            if let parent { arguments += ["-p", parent] }
            parent = try git(arguments, in: folder, environment: [
                "GIT_AUTHOR_NAME": info[0], "GIT_AUTHOR_EMAIL": info[1], "GIT_AUTHOR_DATE": info[2],
                "GIT_COMMITTER_NAME": info[3], "GIT_COMMITTER_EMAIL": info[4], "GIT_COMMITTER_DATE": info[5],
            ])
        }
        guard let head = parent else { return }
        _ = try git(["update-ref", branch, head], in: folder)
    }

    /// A unified diff for one changed file; new files show as all added, binary and huge files as a note.
    nonisolated static func diffText(for change: AppFileChange, in folder: URL, limit: Int = 200_000) -> String {
        let file = folder.appendingPathComponent(change.path)
        var text: String
        if change.status == "new" {
            guard let data = try? Data(contentsOf: file) else { return "The file could not be read." }
            if data.contains(0) { return "Binary file, no text preview." }
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            let body = lines.last == "" ? lines.dropLast() : lines[...]
            text = "@@ new file @@\n" + body.map { "+" + $0 }.joined(separator: "\n")
        } else {
            let output = (try? git(["-c", "core.quotepath=false", "--literal-pathspecs", "diff", "HEAD", "--no-color", "--no-ext-diff", "--no-renames", "--", change.path],
                                   in: folder, trimmed: false)) ?? ""
            if output.contains("Binary files") { return "Binary file, no text preview." }
            // Drop the "diff --git / index / ---/+++" header; the sheet title already names the file.
            text = output.split(separator: "\n", omittingEmptySubsequences: false).drop { !$0.hasPrefix("@@") }.joined(separator: "\n")
            if text.isEmpty { return "No text changes." }
        }
        if text.utf8.count > limit { text = String(text.prefix(limit)) + "\n… diff cut off" }
        return text
    }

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

    /// Parses `status --porcelain -z --no-renames`: NUL-separated "XY path" records with unquoted paths.
    nonisolated private static func parseStatus(_ output: String) -> [AppFileChange] {
        output.split(separator: "\0").compactMap { line in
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
    nonisolated static func git(_ arguments: [String], in folder: URL, token: String? = nil, trimmed: Bool = true, environment: [String: String] = [:]) throws -> String {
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
        process.environment = ProcessInfo.processInfo.environment.merging(["GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"].merging(environment) { _, new in new }) { _, new in new }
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
        let text = String(decoding: data, as: UTF8.self)
        return trimmed ? text.trimmingCharacters(in: .whitespacesAndNewlines) : text
    }
}
