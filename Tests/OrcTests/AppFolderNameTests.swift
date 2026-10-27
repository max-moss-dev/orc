import Testing
@testable import Orc

@Suite struct AppFolderNameTests {
    @Test func cyrillicNamesAreTransliterated() {
        #expect(AppFolderName.slug(for: "Варта") == "varta")
        #expect(AppFolderName.slug(for: "Щоденник Їжі") == "shchodennik-yizhi")
    }

    @Test func plainNamesBecomeHyphenatedLowercase() {
        #expect(AppFolderName.slug(for: "  My  Cool App! ") == "my-cool-app")
        #expect(AppFolderName.slug(for: "Café Notes") == "cafe-notes")
    }

    @Test func collisionsGetANumberedSuffix() {
        #expect(AppFolderName.slug(for: "Варта", avoiding: ["varta"]) == "varta-2")
        #expect(AppFolderName.slug(for: "Варта", avoiding: ["varta", "varta-2"]) == "varta-3")
        #expect(AppFolderName.slug(for: "Chat", avoiding: ["CHAT"]) == "chat-2")
    }

    @Test func emptyOrUnusableNamesFallBackToApp() {
        #expect(AppFolderName.slug(for: "") == "app")
        #expect(AppFolderName.slug(for: "★ ✓") == "app")
        #expect(AppFolderName.slug(for: "", avoiding: ["app"]) == "app-2")
    }
}
