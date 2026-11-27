import Foundation
import Testing
@testable import Orc

@Suite struct DesignSystemTests {
    @Test func catalogHasUniqueIdsAndCompactBodies() {
        let ids = DesignSystem.catalog.map(\.id)
        #expect(ids.count >= 10)
        #expect(Set(ids).count == ids.count)
        #expect(DesignSystem.catalog.allSatisfy { $0.body.count < DesignSystem.maxLength * 2 && $0.body.contains("Colours:") })
    }

    @Test func noChoiceAddsNothingAndChoiceNamesTheSystem() {
        #expect(DesignSystem.promptSection(id: nil) == "")
        #expect(DesignSystem.promptSection(id: "missing") == "")
        let text = DesignSystem.promptSection(id: "linear")
        #expect(text.contains("DESIGN SYSTEM to use: Linear"))
        #expect(text.contains("accessibility wins"))
    }

    @Test func skillsDefaultToAllAndCanBeNarrowed() {
        #expect(AgentSkill.enabled(nil).count == AgentSkill.catalog.count)
        #expect(AgentSkill.promptSection(ids: []) == "")
        let text = AgentSkill.promptSection(ids: ["motion"])
        #expect(text.contains("prefers-reduced-motion"))
        #expect(!text.contains("Charts and data"))
        #expect(AgentSkill.promptSection(ids: nil).count <= AgentSkill.maxTotalLength + 300)
    }

    @Test func extrasFollowTheGuideSwitch() {
        var settings = AppSettings.defaults
        settings.designSystemID = "stripe"
        #expect(!DesignGuide.extras(for: settings).contains("Stripe"))
        settings.designGuideEnabled = false
        #expect(DesignGuide.extras(for: settings) == "")
    }

    @Test func aRequestNamingASystemPicksItOverTheSetting() {
        #expect(DesignSystem.named(in: "rebuild this app in the Notion design system")?.id == "notion")
        #expect(DesignSystem.named(in: "make it look like Linear")?.id == "linear")
        #expect(DesignSystem.named(in: "Stripe style please")?.id == "stripe")
        #expect(DesignSystem.named(in: "why does the Claude engine hang")  == nil)
        var settings = AppSettings.defaults
        settings.designSystemID = "stripe"
        #expect(DesignGuide.extras(for: settings, request: "redo it in Notion style").contains("Notion"))
        #expect(!DesignGuide.extras(for: settings, request: "add a button").contains("Stripe"))
    }

    @Test func newAppHTMLLoadsOrcKitOnceBeforeItsOwnStyles() throws {
        let html = #"<!doctype html><html><HEAD><link rel="stylesheet" href="app.css"></HEAD><body></body></html>"#
        let applied = MiniAppStyleKit.defaultHTML(html)
        let kit = try #require(applied.range(of: MiniAppStyleKit.path))
        let custom = try #require(applied.range(of: "app.css"))
        #expect(kit.lowerBound < custom.lowerBound)
        #expect(MiniAppStyleKit.defaultHTML(applied) == applied)
        #expect(MiniAppStyleKit.defaultHTML("<!doctype html><body>App</body>").hasPrefix("<!doctype html>"))
    }
}
