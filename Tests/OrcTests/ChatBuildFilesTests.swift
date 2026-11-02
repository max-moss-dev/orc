import Foundation
import Testing
@testable import Orc

@MainActor
@Suite struct ChatBuildFilesTests {
    @Test func listsTheFilesInTheOrderTheyAreWritten() {
        let raw = #"""
        {"operation": "update", "name": "Notes", "backend": {"entry": "server.js"}, "html": "<!doctype html>\n<p class=\"a.css\">hi</p>",
          "files": {
            "css/styles.css": ":root{--bg:#fff}",
            "js/main.js": "App.start(\"x.js\": 1)
        """#
        let files = ChatStore.buildFiles(raw)
        #expect(files.map(\.name) == ["index.html", "css/styles.css", "js/main.js"])
        #expect(files.map(\.done) == [true, true, false])
        #expect(files[0].tail == "<!doctype html>\n<p class=\"a.css\">hi</p>")
        #expect(files[1].tail == ":root{--bg:#fff}")
        #expect(files[2].tail.hasPrefix("App.start("))
    }

    @Test func nothingBeforeTheFirstFile() {
        #expect(ChatStore.buildFiles(#"{"operation": "create", "name": "Timer", "#).isEmpty)
    }
}
