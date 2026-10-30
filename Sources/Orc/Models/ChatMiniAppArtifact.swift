import Foundation

/// A chat-generated app is data until the host validates and installs it.
struct ChatMiniAppArtifact: Decodable {
    let name: String
    let details: String?
    let icon: String?
    let html: String
    let operation: String?
    let targetAppID: UUID?
    let permissions: [RuntimeWebAppPermission]?
    /// Extra app files keyed by relative path (backend scripts, styles, data).
    let files: [String: String]?
    let backend: RuntimeWebAppBackend?
    /// Delivery target names; normalized on install (unknown names dropped, mac always kept).
    let targets: [String]?
    /// What the chat can do with the app; omitted on updates keeps the current ones.
    let tools: [AppToolSpec]?
    let skills: [AppSkillSpec]?
    /// Sites the app's web surface may open (needs the webSurface permission).
    let webHosts: [String]?

    static let marker = "```orc-miniapp"

    static func extract(from response: String) throws -> (artifact: Self, visibleText: String)? {
        guard let start = response.range(of: marker) else { return nil }
        let remaining = response[start.upperBound...]
        guard let end = remaining.range(of: "```") else {
            throw ArtifactError.invalid("The app response was incomplete. Ask Chat to try again.")
        }
        let json = remaining[..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard json.utf8.count <= 2_000_000 else { throw ArtifactError.invalid("The generated app is too large.") }
        let artifact = try JSONDecoder().decode(Self.self, from: Data(json.utf8))
        guard !artifact.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              artifact.name.count <= 80, !artifact.html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ArtifactError.invalid("The generated app needs a name and HTML content.")
        }
        guard artifact.operation == nil || ["create", "update"].contains(artifact.operation!) else {
            throw ArtifactError.invalid("App operation must be create or update.")
        }
        if let backend = artifact.backend {
            guard RuntimeWebAppBackend.supportedRuntimes.contains(backend.runtime) else {
                throw ArtifactError.invalid("Backend runtime must be one of: " + RuntimeWebAppBackend.supportedRuntimes.joined(separator: ", ") + ".")
            }
            // The entry may come from files or, on updates, already exist in the app folder; install checks that.
            guard isSafeRelativePath(backend.entry) else {
                throw ArtifactError.invalid("Invalid backend entry path: " + backend.entry)
            }
        }
        for tool in artifact.tools ?? [] where tool.name.range(of: "^[A-Za-z][A-Za-z0-9_]{0,63}$", options: .regularExpression) == nil {
            throw ArtifactError.invalid("Invalid tool name: " + tool.name)
        }
        for host in artifact.webHosts ?? [] where !WebSurfaceService.isValidHost(host.lowercased()) {
            throw ArtifactError.invalid("Invalid web host (use a bare host like music.youtube.com): " + host)
        }
        for path in (artifact.files ?? [:]).keys where !isSafeRelativePath(path) || ["manifest.json", "index.html"].contains(path) {
            throw ArtifactError.invalid("Invalid app file path: " + path)
        }
        let visible = String(response[..<start.lowerBound]) + String(remaining[end.upperBound...])
        return (artifact, visible.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func isSafeRelativePath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.isEmpty && !path.hasPrefix("/") && path.count <= 200
            && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") }
    }

    enum ArtifactError: LocalizedError {
        case invalid(String)
        var errorDescription: String? {
            switch self { case .invalid(let message): message }
        }
    }
}
