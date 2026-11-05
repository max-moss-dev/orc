import Foundation

/// One test an app declares in its manifest's `tests`. Orc runs every app's tests, plus its own built-in checks, after each
/// change the chat makes, and sends failures back to the chat to fix.
///
/// - `dom`: `script` is the body of an async function run in the app's live page. It passes when it returns true,
///   undefined or `{ok: true}`, and fails when it returns false, `{ok: false, message}` or throws. Helpers in scope:
///   `assert(condition, message)`, `wait(ms)`, `$(selector)`, `$$(selector)`, `style(elementOrSelector)`,
///   `color(cssColor)` (to `{r, g, b, a}`) and `contrast(colorA, colorB)` (WCAG ratio).
/// - `visual`: runs `setup` (optional), then takes a screenshot of the page or of `selector`, then runs `script` (optional)
///   like a dom test. Without a script it cannot fail on its own: the screenshot goes to the chat with `expect`.
struct AppTestSpec: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case dom, visual }

    var id: String
    var title: String
    var kind: Kind
    var script: String?
    var setup: String?
    var selector: String?
    /// What a visual test's screenshot must show, in words.
    var expect: String?
    /// The page the test runs in: "main" (default) or another zone the app declares, such as "island".
    var zone: String?

    init(id: String, title: String, kind: Kind = .dom, script: String? = nil, setup: String? = nil, selector: String? = nil, expect: String? = nil, zone: String? = nil) {
        self.zone = zone
        self.id = id
        self.title = title
        self.kind = kind
        self.script = script
        self.setup = setup
        self.selector = selector
        self.expect = expect
    }

    enum CodingKeys: String, CodingKey { case id, title, kind, script, setup, selector, expect, zone }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? id
        kind = (try? container.decodeIfPresent(Kind.self, forKey: .kind)) ?? .dom
        script = try container.decodeIfPresent(String.self, forKey: .script)
        setup = try container.decodeIfPresent(String.self, forKey: .setup)
        selector = try container.decodeIfPresent(String.self, forKey: .selector)
        expect = try container.decodeIfPresent(String.self, forKey: .expect)
        zone = try container.decodeIfPresent(String.self, forKey: .zone)
    }

    static let maxCount = 80

    /// Drops tests that cannot run (bad id, duplicate id, a dom test without a script, a visual test with nothing to
    /// check), trims the text and keeps at most `maxCount`. Nil stays nil, so an omitted list keeps the current one.
    static func normalized(_ tests: [AppTestSpec]?) -> [AppTestSpec]? {
        guard let tests else { return nil }
        var seen = Set<String>()
        var result: [AppTestSpec] = []
        for var test in tests {
            test.id = test.id.trimmingCharacters(in: .whitespacesAndNewlines)
            test.title = test.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if test.title.isEmpty { test.title = test.id }
            test.script = test.script.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            test.setup = test.setup.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            test.selector = test.selector.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            test.expect = test.expect.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            guard !test.id.isEmpty, test.id.count <= 64,
                  test.id.allSatisfy({ $0.isLetter || $0.isNumber || "_-.".contains($0) }),
                  seen.insert(test.id).inserted else { continue }
            switch test.kind {
            case .dom: guard test.script != nil else { continue }
            case .visual: guard test.script != nil || test.expect != nil else { continue }
            }
            result.append(test)
            if result.count == maxCount { break }
        }
        return result
    }
}

/// The outcome of one check or test.
struct AppTestResult: Codable, Equatable, Identifiable {
    enum Status: String, Codable { case pass, fail, review, skip }

    var id: String
    var title: String
    /// "builtin" for Orc's own checks, or the test's kind.
    var kind: String
    var status: Status
    var message: String?
    /// A visual test's screenshot.
    var screenshot: String?
    /// A visual test's expectation, for whoever looks at the screenshot.
    var expect: String?
}

/// Every result of one run for one app.
struct AppTestReport: Codable, Equatable {
    var appID: UUID
    var appName: String
    var ranAt: Date
    var results: [AppTestResult]

    static let followUpPrefix = "Test results for "
    /// Fix rounds the chat gets after a change before Orc stops and asks the user.
    static let maxFixRounds = 3

    var failed: [AppTestResult] { results.filter { $0.status == .fail } }
    var passed: Int { results.filter { $0.status == .pass }.count }
    var review: [AppTestResult] { results.filter { $0.status == .review } }
    /// Screenshots the chat should look at: of failed tests and of tests only a look can check.
    var screenshots: [String] { results.filter { $0.status == .fail || $0.status == .review }.compactMap(\.screenshot) }

    /// One line for a notice or the chat: "12 passed, 1 failed".
    var headline: String {
        var parts = ["\(passed) passed"]
        if !failed.isEmpty { parts.append("\(failed.count) failed") }
        if !review.isEmpty { parts.append("\(review.count) to look at") }
        let skipped = results.filter { $0.status == .skip }.count
        if skipped > 0 { parts.append("\(skipped) skipped") }
        return parts.joined(separator: ", ")
    }

    /// One line per result, failed first: "✗ title: reason", "✓ title", "◎ title (look)", "– title (skipped)".
    var resultList: String {
        func line(_ result: AppTestResult) -> String {
            let reason = result.message.map { ": \(Self.oneLine($0))" } ?? ""
            switch result.status {
            case .fail: return "✗ \(result.title)\(reason)"
            case .pass: return "✓ \(result.title)"
            case .review: return "◎ \(result.title) (look at the screenshot)"
            case .skip: return "– \(result.title) (skipped\(reason))"
            }
        }
        let order: [AppTestResult.Status] = [.fail, .review, .pass, .skip]
        return order.flatMap { status in results.filter { $0.status == status }.map(line) }.joined(separator: "\n")
    }

    /// What the chat shows under the reply that changed the app.
    var summary: String {
        "Tests: \(headline).\n" + resultList
    }

    /// What identifies these failures, to tell a round that changed nothing from one that made progress.
    var failureSignature: String {
        failed.map { "\($0.id)|\($0.message ?? "")" }.sorted().joined(separator: "\n")
    }

    /// The message sent back to the chat when something failed; the screenshots go with it as images. `request` is what
    /// the user last asked for: a failing test may check exactly the behaviour the user asked to change.
    func followUp(round: Int, of rounds: Int = maxFixRounds, request: String? = nil) -> String {
        var text = "\(Self.followUpPrefix)\(appName) after your change (fix round \(round) of \(rounds)): \(headline).\n"
        if let request = request?.trimmingCharacters(in: .whitespacesAndNewlines), !request.isEmpty {
            let quoted = request.count > 1200 ? String(request.prefix(1200)) + "…" : request
            text += "\nThe user's request (it outranks the tests):\n<request>\n\(quoted)\n</request>\n\n"
        }
        text += "For each failure decide first: is the test still right after the user's request? If the test checks behaviour the user asked to change (a tooltip they asked to move, a layout or text they asked to replace), the test is outdated: rewrite it to check the new behaviour, or remove it, in the tests list of the same update, and say so in one line. Otherwise the code is wrong: fix the code, not the test. Then send the updated orc-miniapp block; Orc runs all tests again after the update.\n"
        text += "\nAll results:\n\(resultList)\n"
        for result in failed {
            text += "\nFAILED \(result.id) (\(result.title))"
            if let message = result.message { text += ":\n\(message)" }
            if let expect = result.expect { text += "\nExpected on screen: \(expect)" }
            if let screenshot = result.screenshot { text += "\nScreenshot: \((screenshot as NSString).lastPathComponent)" }
            text += "\n"
        }
        for result in review {
            text += "\nCHECK BY LOOKING \(result.id) (\(result.title)): the screenshot \(((result.screenshot ?? "") as NSString).lastPathComponent) must show: \(result.expect ?? "what the title says")\n"
        }
        return text
    }

    private static func oneLine(_ text: String) -> String {
        let line = text.split(separator: "\n").first.map(String.init) ?? text
        return line.count > 160 ? String(line.prefix(160)) + "…" : line
    }
}
