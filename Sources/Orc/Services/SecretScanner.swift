import Foundation

/// One suspected secret. `redactedSample` never holds more than the first four characters.
struct SecretFinding: Equatable {
    let file: String
    let line: Int
    let kind: String
    let redactedSample: String

    var summary: String { "\(file):\(line) \(kind)" }
}

/// Pure scanner for secrets in text or in the added lines of a unified diff. Used before commit and push.
enum SecretScanner {
    private struct Rule {
        let kind: String
        let regex: NSRegularExpression
        /// Capture group holding the secret itself (0 = whole match).
        let group: Int
    }

    private static func rule(_ kind: String, _ pattern: String, group: Int = 0) -> Rule {
        Rule(kind: kind, regex: try! NSRegularExpression(pattern: pattern), group: group)
    }

    private static let rules: [Rule] = [
        rule("GitHub token", #"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})"#),
        rule("AWS access key id", #"\b(?:AKIA|ASIA)[A-Z0-9]{16}\b"#),
        rule("Private key", #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----"#),
        rule("Anthropic API key", #"\bsk-ant-[A-Za-z0-9_\-]{20,}"#),
        rule("OpenAI-style API key", #"\bsk-[A-Za-z0-9_\-]{32,}"#),
        rule("Slack token", #"\bxox[baprs]-[A-Za-z0-9\-]{10,}"#),
        rule("Google API key", #"\bAIza[0-9A-Za-z_\-]{35}\b"#),
        rule("Hard-coded credential", #"(?i)\b(?:api[_-]?key|secret|token|passw(?:or)?d)\s*[:=]\s*["']([^"']{16,})["']"#, group: 1),
    ]

    /// Scans plain text, numbering lines from 1.
    static func scan(text: String, file: String) -> [SecretFinding] {
        var findings = fileNameFinding(file).map { [$0] } ?? []
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            findings += scan(line: line, number: index + 1, file: file)
        }
        return findings
    }

    /// Scans the added lines of a unified diff (`git diff`). Added files with a sensitive name are flagged too.
    static func scan(diff: String) -> [SecretFinding] {
        var findings: [SecretFinding] = []
        var file = ""
        var lineNumber = 0
        var isNewFile = false
        var inHunk = false
        for raw in diff.components(separatedBy: "\n") {
            if raw.hasPrefix("diff --git ") {
                inHunk = false
                isNewFile = false
                file = ""
            } else if raw.hasPrefix("new file mode") {
                isNewFile = true
            } else if !inHunk, raw.hasPrefix("+++ ") {
                var path = String(raw.dropFirst(4))
                if let tab = path.firstIndex(of: "\t") { path = String(path[..<tab]) }
                guard path != "/dev/null" else { continue }
                file = path.hasPrefix("b/") ? String(path.dropFirst(2)) : path
                if isNewFile, let finding = fileNameFinding(file) { findings.append(finding) }
            } else if raw.hasPrefix("@@") {
                inHunk = true
                if let range = raw.range(of: #"\+(\d+)"#, options: .regularExpression) {
                    lineNumber = (Int(raw[range].dropFirst()) ?? 1) - 1
                }
            } else if inHunk, raw.hasPrefix("+") {
                lineNumber += 1
                findings += scan(line: String(raw.dropFirst()), number: lineNumber, file: file)
            } else if inHunk, raw.hasPrefix(" ") {
                lineNumber += 1
            }
        }
        return findings
    }

    /// Findings for a file that should not be committed by name (env files, private keys, certificates).
    static func fileNameFinding(_ path: String) -> SecretFinding? {
        let name = (path as NSString).lastPathComponent
        let lowered = name.lowercased()
        let isEnv = lowered == ".env" || (lowered.hasPrefix(".env.") && ![".example", ".sample", ".template"].contains { lowered.hasSuffix($0) })
        let isKey = ["id_rsa", "id_ed25519"].contains(lowered) || lowered.hasSuffix(".pem") || lowered.hasSuffix(".p12")
        guard isEnv || isKey else { return nil }
        return SecretFinding(file: path, line: 1, kind: isEnv ? "Environment file" : "Private key or certificate file", redactedSample: name)
    }

    static func redact(_ value: String) -> String { String(value.prefix(4)) + "…" }

    static func message(for findings: [SecretFinding], action: String) -> String {
        let shown = findings.prefix(10).map { "\($0.file):\($0.line) \($0.kind) (\($0.redactedSample))" }
        let more = findings.count > shown.count ? "\n…and \(findings.count - shown.count) more." : ""
        return "Blocked \(action): possible secrets found.\n" + shown.joined(separator: "\n") + more
            + "\nRemove them (or add the file to .gitignore) and try again."
    }

    private static func scan(line: String, number: Int, file: String) -> [SecretFinding] {
        guard line.count < 5_000 else { return [] }
        let ns = line as NSString
        var taken: [NSRange] = []
        var findings: [SecretFinding] = []
        for rule in rules {
            for match in rule.regex.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                guard !taken.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else { continue }
                let range = match.range(at: rule.group)
                guard range.location != NSNotFound else { continue }
                let value = ns.substring(with: range)
                guard !isPlaceholder(value) else { continue }
                taken.append(match.range)
                findings.append(SecretFinding(file: file, line: number, kind: rule.kind, redactedSample: redact(value)))
            }
        }
        return findings
    }

    private static func isPlaceholder(_ value: String) -> Bool {
        let lowered = value.lowercased()
        if ["example", "your-", "your_", "<", ">", "placeholder", "changeme", "${", "process.env", "xxxx"].contains(where: lowered.contains) { return true }
        let body = lowered.filter { $0.isLetter || $0.isNumber }
        return Set(body.dropFirst(4)).count <= 1
    }
}
