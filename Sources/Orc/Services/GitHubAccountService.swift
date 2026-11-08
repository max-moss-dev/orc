import Foundation

struct GitHubUser: Equatable {
    let login: String
    let id: Int
    var noreplyEmail: String { "\(id)+\(login)@users.noreply.github.com" }
}

enum GitHubError: LocalizedError {
    case notConnected
    case api(String)

    var errorDescription: String? {
        switch self {
        case .notConnected: "Connect a GitHub account in Configuration first."
        case .api(let message): message
        }
    }
}

/// The user's GitHub account. The token is only handed to `git` per command, never written into a repository.
@MainActor
final class GitHubAccountService: ObservableObject {
    static let shared = GitHubAccountService()

    @Published private(set) var user: GitHubUser?
    @Published private(set) var busy = false
    @Published private(set) var error: String?

    var token: String? { Self.readToken() }
    var isConnected: Bool { user != nil }

    private init() {
        if token != nil { Task { await refresh() } }
    }

    // MARK: Connect

    func connect(token raw: String) async {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let user = try await Self.fetchUser(token: token)
            Self.saveToken(token)
            self.user = user
        } catch { self.error = error.localizedDescription }
    }

    /// Reuses an existing `gh auth login`, so there is nothing to paste.
    func connectWithGitHubCLI() async {
        busy = true; error = nil
        let token = await Task.detached { Self.githubCLIToken() }.value
        busy = false
        guard let token else {
            error = "GitHub CLI is not installed or not signed in. Run gh auth login in Terminal."
            return
        }
        await connect(token: token)
    }

    func disconnect() {
        Self.deleteToken()
        user = nil
        error = nil
    }

    func refresh() async {
        guard let token else { user = nil; return }
        do { user = try await Self.fetchUser(token: token) }
        catch GitHubError.api(let message) where message.contains("Bad credentials") {
            error = "The saved GitHub token is no longer valid."
            user = nil
        } catch { /* offline: keep the last known state */ }
    }

    static var githubCLIAvailable: Bool { githubCLIPath() != nil }

    // MARK: API

    func createRepository(name: String, details: String, isPrivate: Bool) async throws -> (cloneURL: String, htmlURL: String) {
        guard let token else { throw GitHubError.notConnected }
        let body: [String: Any] = ["name": name, "description": String(details.prefix(300)), "private": isPrivate, "auto_init": false]
        let object = try await Self.request("POST", "/user/repos", token: token, body: body)
        guard let clone = object["clone_url"] as? String, let html = object["html_url"] as? String else {
            throw GitHubError.api("GitHub returned an unexpected answer.")
        }
        return (clone, html)
    }

    /// Turns GitHub Pages on for `branch` of the repository, or points an existing Pages site at it, and returns the address.
    /// A free account can only do this for public repositories; GitHub's own message says so when it refuses.
    func enablePages(owner: String, repo: String, branch: String) async throws -> URL {
        guard let token else { throw GitHubError.notConnected }
        let path = "/repos/\(owner)/\(repo)/pages"
        let source: [String: Any] = ["source": ["branch": branch, "path": "/"]]
        var object: [String: Any]
        do {
            object = try await Self.request("POST", path, token: token, body: source)
        } catch GitHubError.api(let message) where message.lowercased().contains("already exists") {
            _ = try await Self.request("PUT", path, token: token, body: source)
            object = try await Self.request("GET", path, token: token, body: nil)
        }
        if object["html_url"] == nil { object = try await Self.request("GET", path, token: token, body: nil) }
        guard let text = object["html_url"] as? String, let url = URL(string: text) else {
            throw GitHubError.api("GitHub did not return the address of the site.")
        }
        return url
    }

    private static func fetchUser(token: String) async throws -> GitHubUser {
        let object = try await request("GET", "/user", token: token, body: nil)
        guard let login = object["login"] as? String, let id = object["id"] as? Int else {
            throw GitHubError.api("GitHub returned an unexpected answer.")
        }
        return GitHubUser(login: login, id: id)
    }

    private static func request(_ method: String, _ path: String, token: String, body: [String: Any]?) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://api.github.com" + path)!)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Orc", forHTTPHeaderField: "User-Agent")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let object = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            var message = object["message"] as? String ?? "GitHub request failed (\(status))."
            if let detail = (object["errors"] as? [[String: Any]])?.compactMap({ $0["message"] as? String }).first {
                message += " " + detail
            }
            throw GitHubError.api(message)
        }
        return object
    }

    // MARK: GitHub CLI

    nonisolated private static func githubCLIPath() -> String? {
        let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/gh" }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    nonisolated private static func githubCLIToken() -> String? {
        guard let path = githubCLIPath() else { return nil }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["auth", "token"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return token?.isEmpty == false ? token : nil
        } catch { return nil }
    }

    // MARK: Token storage

    /// A private file instead of the Keychain: Orc is ad-hoc signed, so every rebuild would make macOS ask for the
    /// login password again. The file is readable by the current user only, like the GitHub CLI's own credentials.
    private static var tokenFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OrcPM/github-token")
    }

    private static func readToken() -> String? {
        guard let text = try? String(contentsOf: tokenFile, encoding: .utf8) else { return nil }
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }

    private static func saveToken(_ token: String) {
        try? FileManager.default.createDirectory(at: tokenFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: tokenFile.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600])
    }

    private static func deleteToken() {
        try? FileManager.default.removeItem(at: tokenFile)
    }
}
