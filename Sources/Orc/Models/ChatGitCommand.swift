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
}
