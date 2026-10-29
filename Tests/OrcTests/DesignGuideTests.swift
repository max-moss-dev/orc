import Foundation
import Testing
@testable import Orc

@Suite struct DesignGuideTests {
    private func tempFile(_ text: String?) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("design-\(UUID().uuidString).md")
        if let text { try text.write(to: url, atomically: true, encoding: .utf8) }
        return url
    }

    @Test func disabledGuideAddsNothing() throws {
        #expect(DesignGuide.promptSection(enabled: false, overrideURL: try tempFile(nil)) == "")
    }

    @Test func builtInGuideCarriesThePriorityRule() throws {
        let text = DesignGuide.promptSection(enabled: true, overrideURL: try tempFile(nil))
        #expect(text.contains("The user's own words win"))
        #expect(text.contains("prefers-reduced-motion"))
        #expect(text.contains("keep its established look"))
    }

    @Test func overrideFileReplacesTheGuideBody() throws {
        let url = try tempFile("Use only monochrome and no motion.")
        defer { try? FileManager.default.removeItem(at: url) }
        let text = DesignGuide.promptSection(enabled: true, overrideURL: url)
        #expect(text.contains("Use only monochrome and no motion."))
        #expect(!text.contains("Calm base, colour where it means something"))
        #expect(text.contains("The user's own words win"))
    }

    @Test func emptyOverrideFallsBackAndLongOverrideIsCapped() throws {
        let empty = try tempFile("  \n ")
        #expect(DesignGuide.current(overrideURL: empty) == DesignGuide.builtIn)
        let long = try tempFile(String(repeating: "x", count: 20_000))
        #expect(DesignGuide.current(overrideURL: long).count == DesignGuide.maxLength)
    }

    @Test func builtInStaysCompact() {
        #expect(DesignGuide.builtIn.count < DesignGuide.maxLength)
    }
}
