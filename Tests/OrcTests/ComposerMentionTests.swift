import Foundation
import Testing
@testable import Orc

@Suite struct ComposerMentionTests {
    @Test func queryNeedsAWordStartingWithAt() {
        #expect(ComposerMention.query(in: "@", caret: 1)?.query == "")
        #expect(ComposerMention.query(in: "build this @lin", caret: 15)?.query == "lin")
        #expect(ComposerMention.query(in: "build this @lin", caret: 15)?.range == NSRange(location: 11, length: 4))
        #expect(ComposerMention.query(in: "mail me@x", caret: 9) == nil)
        #expect(ComposerMention.query(in: "@linear done", caret: 12) == nil)
        #expect(ComposerMention.query(in: "a\n@is", caret: 5)?.query == "is")
    }

    @Test func listHasStylesAndTheMacIsland() {
        #expect(ComposerMention.styles.count == DesignSystem.catalog.count)
        #expect(ComposerMention.zones.map(\.token) == ["island"])
        #expect(ComposerMention.zones.first?.detail == "Mac")
        #expect(ComposerMention.matches("lin").map(\.token) == ["linear"])
        #expect(ComposerMention.matches("isl").map(\.token) == ["island"])
        #expect(ComposerMention.matches("", kind: .zone).count == 1)
        #expect(ComposerMention.matches("zzz").isEmpty)
    }

    @Test func mentionsReachThePrompt() {
        #expect(DesignSystem.named(in: "make a timer @linear please")?.id == "linear")
        #expect(DesignSystem.named(in: "email me@linear.com") == nil)
        #expect(ComposerMention.zonePrompt(for: "show the timer in @island").contains("island"))
        #expect(ComposerMention.zonePrompt(for: "no zone here").isEmpty)
        #expect(ComposerMention.zones(in: "@island and @Island").count == 1)
    }

    @Test func shortcutsAreLenientAndGroupedIntoTabs() throws {
        let json = #"{"id":"a","name":"A","shortcuts":[{"title":"Search","keys":"⌘+F"},{"title":"Play","keys":["Space"],"group":"Playback"},{"title":"","keys":["x"]},{"title":"No keys","keys":[]}]}"#
        let manifest = try JSONDecoder().decode(RuntimeWebAppManifest.self, from: Data(json.utf8))
        #expect(manifest.shortcuts?.map(\.keys) == [["⌘", "F"], ["Space"]])
        let app = MiniAppDefinition(kind: "runtimeWeb", name: "A", icon: "star", runtimeWebManifest: manifest)
        let tab = try #require(ShortcutTab.app(app, keepEmpty: false))
        #expect(tab.groups.map(\.title) == ["Shortcuts", "Playback"])
        #expect(tab.matching("play").map(\.title) == ["A · Playback"])
        #expect(tab.matching("⌘").count == 1)
        #expect(ShortcutTab.orc().matching("screenshot").first?.items.count == 1)
    }

    @Test func zoneSummaryOnlyWhenThereIsAnotherZone() throws {
        let plain = try JSONDecoder().decode(RuntimeWebAppManifest.self, from: Data(#"{"id":"a","name":"A"}"#.utf8))
        #expect(plain.zoneSummary().isEmpty)
        let island = try JSONDecoder().decode(RuntimeWebAppManifest.self, from: Data(#"{"id":"a","name":"A","surfaces":[{"zone":"island"}]}"#.utf8))
        #expect(island.zoneSummary().map(\.zone) == ["App", "Dynamic Island"])
        #expect(island.zoneSummary().map(\.devices) == ["Mac", "Mac"])
    }
}

@Suite struct AgentInstructionsTests {
    @Test func builderPromptCarriesIslandAndShortcutInstructions() {
        let text = AgentInstructions.builder(settings: AppSettings.defaults, request: "make a timer")
        #expect(text.contains(AgentInstructions.island))
        #expect(text.contains(AgentInstructions.shortcuts))
        #expect(text.contains(AgentInstructions.appSettings))
        #expect(text.contains(AgentInstructions.icon))
        #expect(text.contains("orc-miniapp"))
    }

    @Test func settingsListsTheTopicsAnAgentReads() {
        let ids = AgentInstructions.topics(settings: AppSettings.defaults).map(\.id)
        #expect(Array(ids.prefix(6)) == ["builder", "island", "shortcuts", "appSettings", "tests", "reuse"])
        #expect(AgentInstructions.builder(settings: AppSettings.defaults, request: "").contains("Reuse (DRY)"))
        #expect(ids.contains("guide"))
    }
}
