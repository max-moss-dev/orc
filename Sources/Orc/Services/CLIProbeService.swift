import Foundation

struct CLIStatus: Equatable {
    var codexExists: Bool
    var claudeExists: Bool
    var geminiExists: Bool

    var summary: String {
        let available = [
            codexExists ? "Codex" : nil,
            claudeExists ? "Claude" : nil,
            geminiExists ? "Gemini" : nil
        ].compactMap(\.self)

        if available.isEmpty {
            return "Codex, Claude, and Gemini paths need attention."
        }
        return "\(available.joined(separator: ", ")) CLI\(available.count == 1 ? "" : "s") found."
    }
}

struct CLIProbeService {
    func check(settings: AppSettings) -> CLIStatus {
        CLIStatus(
            codexExists: FileManager.default.isExecutableFile(atPath: settings.codexPath),
            claudeExists: FileManager.default.isExecutableFile(atPath: settings.claudePath),
            geminiExists: FileManager.default.isExecutableFile(atPath: settings.geminiPath ?? AppSettings.defaultGeminiPath)
        )
    }
}
