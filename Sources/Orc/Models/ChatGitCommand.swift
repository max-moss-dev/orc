import Foundation

/// A git request from chat ("commit this", "push it"). Data until the host runs it on the app's own repository.
struct ChatGitCommand: Decodable {
    let action: String
    let message: String?
    let targetAppID: UUID?
    let `private`: Bool?

    static let marker = "```orc-git"
    static let actions: Set<String> = ["commit", "push", "commit_and_push", "pull", "create_repo"]

    static func extract(from response: String) -> (command: Self, visibleText: String)? {
        guard let start = response.range(of: marker),
              let end = response[start.upperBound...].range(of: "```") else { return nil }
        let json = response[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let command = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)),
              actions.contains(command.action) else { return nil }
        let visible = String(response[..<start.lowerBound]) + String(response[end.upperBound...])
        return (command, visible.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Decides which app a chat git command may act on. In a dedicated app conversation only that app is allowed;
    /// a different `targetAppID` is refused rather than retargeted. In a general conversation the id is required.
    static func resolveTarget(commandTarget: UUID?, scopedApp: MiniAppDefinition?,
                              installed: (UUID) -> MiniAppDefinition?) -> Result<MiniAppDefinition, ChatGitTargetError> {
        if let scopedApp {
            if let commandTarget, commandTarget != scopedApp.id { return .failure(.otherApp) }
            return .success(scopedApp)
        }
        guard let commandTarget else { return .failure(.missing) }
        guard let app = installed(commandTarget) else { return .failure(.unknown) }
        return .success(app)
    }
}

enum ChatGitTargetError: Error, Equatable {
    case otherApp, missing, unknown

    var message: String {
        switch self {
        case .otherApp: "This conversation can only run git on its own app. Open the other app's conversation, or the general chat, to do that."
        case .missing: "Tell me which app this git request is for."
        case .unknown: "I could not find that app among the installed apps, so I did not run the git request."
        }
    }
}
