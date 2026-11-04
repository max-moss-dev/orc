import Foundation
import Testing
@testable import Orc

@Suite struct AppTestRunnerTests {
    private func folder(_ files: [String: String]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("orc-apptests-" + UUID().uuidString, isDirectory: true)
        for (name, content) in files {
            let file = url.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: file, atomically: true, encoding: .utf8)
        }
        return url
    }

    @Test func specsDropTestsThatCannotRun() throws {
        let decoded = try JSONDecoder().decode([AppTestSpec].self, from: Data("""
        [{"id":"caret-white","title":"Caret is white","kind":"dom","script":"return true"},
         {"id":"caret-white","title":"Duplicate","script":"return true"},
         {"id":"no script","title":"Bad id","script":"return true"},
         {"id":"empty","title":"No script"},
         {"id":"look","title":"Header looks right","kind":"visual","expect":"A dark header"},
         {"id":"odd","kind":"something","script":"return 1"}]
        """.utf8))
        let tests = try #require(AppTestSpec.normalized(decoded))
        #expect(tests.map(\.id) == ["caret-white", "look", "odd"])
        #expect(tests[1].kind == .visual)
        #expect(tests[2].kind == .dom)
        #expect(tests[2].title == "odd")
        #expect(AppTestSpec.normalized(nil) == nil)
    }

    @Test func staticChecksFindBrokenScriptsJSONAndMissingFiles() throws {
        let url = try folder([
            "index.html": #"<html><head><link rel="stylesheet" href="css/styles.css"><script src="vendor/orc-ui.js"></script><script src="js/main.js"></script><script src="js/gone.js"></script><script src="https://example.com/x.js"></script></head><body><div id="app"></div><script>const a = ;</script></body></html>"#,
            "css/styles.css": "body {}",
            "vendor/orc-ui.js": "this is not javascript (",
            "js/main.js": "window.App = window.App || {};\nApp.start = () => { return 1 };",
            "js/broken.js": "function x( {",
            "data.json": "{\"a\": 1,}",
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let results = AppTestRunner.staticChecks(folder: url, manifest: nil)
        let byID = Dictionary(uniqueKeysWithValues: results.map { ($0.id, $0) })
        let syntax = try #require(byID["orc.js-syntax"])
        #expect(syntax.status == .fail)
        #expect(syntax.message?.contains("js/broken.js") == true)
        #expect(syntax.message?.contains("inline script 1") == true)
        // vendor/ holds code Orc installs, not the app's.
        #expect(syntax.message?.contains("vendor") == false)
        #expect(syntax.message?.contains("main.js") == false)
        #expect(byID["orc.json"]?.status == .fail)
        let files = try #require(byID["orc.files"])
        #expect(files.status == .fail)
        #expect(files.message?.contains("js/gone.js") == true)
        #expect(files.message?.contains("example.com") == false)
    }

    @Test func cleanAppPassesTheStaticChecks() throws {
        let url = try folder([
            "index.html": #"<html><body><div id="app"></div><script src="js/main.js?v=2"></script><script type="application/json">{"a":1}</script></body></html>"#,
            "js/main.js": "document.getElementById('app').textContent = `ok ${1 + 1}`;",
            "manifest.json": "{\"id\": \"x\"}",
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        let results = AppTestRunner.staticChecks(folder: url, manifest: nil)
        #expect(results.allSatisfy { $0.status == .pass })
    }

    @Test func reportFollowUpListsFailuresAndScreenshots() {
        let report = AppTestReport(appID: UUID(), appName: "Notes", ranAt: Date(), results: [
            AppTestResult(id: "orc.js-syntax", title: "Scripts parse", kind: "builtin", status: .pass),
            AppTestResult(id: "caret-white", title: "Caret is white", kind: "dom", status: .fail, message: "caret is rgb(0, 0, 0)"),
            AppTestResult(id: "header", title: "Header", kind: "visual", status: .review, screenshot: "/tmp/r/header.png", expect: "A dark header"),
        ])
        #expect(report.headline == "1 passed, 1 failed, 1 to look at")
        #expect(report.summary.contains("Failed: Caret is white: caret is rgb(0, 0, 0)"))
        let text = report.followUp(round: 2)
        #expect(text.hasPrefix(AppTestReport.followUpPrefix + "Notes"))
        #expect(text.contains("round 2 of 3"))
        #expect(text.contains("FAILED caret-white"))
        #expect(text.contains("header.png must show: A dark header"))
        #expect(report.screenshots == ["/tmp/r/header.png"])
    }

    @Test func followUpPutsTheUserRequestAboveTheTests() {
        let report = AppTestReport(appID: UUID(), appName: "Tasks", ranAt: Date(), results: [
            AppTestResult(id: "tooltip", title: "Description shows in a tooltip", kind: "dom", status: .fail, message: "No tooltip"),
        ])
        let text = report.followUp(round: 1, of: 4, request: "Move the description from the tooltip to the info line")
        #expect(text.contains("fix round 1 of 4"))
        #expect(text.contains("<request>\nMove the description from the tooltip to the info line\n</request>"))
        #expect(text.contains("the test is outdated"))
        let same = AppTestReport(appID: UUID(), appName: "Tasks", ranAt: Date(), results: report.results)
        #expect(same.failureSignature == report.failureSignature)
        #expect(AppTestReport(appID: UUID(), appName: "Tasks", ranAt: Date(), results: []).failureSignature.isEmpty)
    }
}
