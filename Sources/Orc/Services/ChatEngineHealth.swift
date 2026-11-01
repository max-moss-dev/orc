import Foundation

/// What is wrong with a Chat engine that stops it from answering.
enum ChatEngineProblem: Equatable {
    case notInstalled, signedOut
}

/// The last known state of each Chat engine's CLI, so the composer and Settings can say what to fix before a message fails.
@MainActor
final class ChatEngineHealth: ObservableObject {
    static let shared = ChatEngineHealth()

    @Published private(set) var statuses: [WorkerKind: ChatEngineStatus] = [:]
    @Published private(set) var checking = false

    /// Nil until the engine has been checked, and when it is ready.
    func problem(for engine: WorkerKind) -> ChatEngineProblem? {
        guard let status = statuses[engine] else { return nil }
        if status.executable == nil { return .notInstalled }
        return status.login == .signedOut ? .signedOut : nil
    }

    func isReady(_ engine: WorkerKind) -> Bool { statuses[engine] != nil && problem(for: engine) == nil }

    func refresh() async {
        guard !checking else { return }
        checking = true
        for engine in WorkerKind.allCases { statuses[engine] = await engine.chatStatus() }
        checking = false
    }
}

extension WorkerKind {
    /// The command that installs the CLI, and a second way when the first needs something the Mac may not have.
    var installCommand: String {
        switch self {
        case .codex: "npm install -g @openai/codex"
        case .claude: "curl -fsSL https://claude.ai/install.sh | bash"
        case .antigravity: "curl -fsSL https://antigravity.google/cli/install.sh | bash"
        }
    }

    var installAlternative: String {
        switch self {
        case .codex: "brew install codex"
        case .claude: "npm install -g @anthropic-ai/claude-code"
        case .antigravity: "curl -fsSL https://antigravity.google/cli/install.sh | bash"
        }
    }

    var loginCommand: String {
        switch self {
        case .codex: "codex login"
        case .claude: "claude auth login"
        // Signing in happens on the first run without arguments.
        case .antigravity: "agy"
        }
    }
}
