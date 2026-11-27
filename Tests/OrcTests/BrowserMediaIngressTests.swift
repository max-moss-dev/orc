import Foundation
import Testing
@testable import Orc

@MainActor
struct BrowserMediaIngressTests {
    @Test func onlyTheThreeSitesAndTheirHosts() {
        #expect(BrowserMediaIngress.pageHostAllowed(site: "pinterest", host: "www.pinterest.com"))
        #expect(!BrowserMediaIngress.pageHostAllowed(site: "pinterest", host: "pinterest.com.evil.org"))
        #expect(!BrowserMediaIngress.pageHostAllowed(site: "youtube", host: "instagram.com"))
        #expect(BrowserMediaIngress.pageHostAllowed(site: "youtube", host: "youtu.be"))
        #expect(BrowserMediaIngress.allowedImageURL("https://i.pinimg.com/736x/a/b.jpg") != nil)
        #expect(BrowserMediaIngress.allowedImageURL("http://i.pinimg.com/736x/a/b.jpg") == nil)
        #expect(BrowserMediaIngress.allowedImageURL("https://evil.example/x.jpg") == nil)
        #expect(BrowserMediaIngress.allowedImageURL("https://127.0.0.1/x.jpg") == nil)
    }

    @Test func pinImageUpgradesToTheOriginal() throws {
        let url = try #require(URL(string: "https://i.pinimg.com/736x/ab/cd/x.jpg"))
        #expect(BrowserMediaIngress.pinOriginal(url)?.absoluteString == "https://i.pinimg.com/originals/ab/cd/x.jpg")
        let other = try #require(URL(string: "https://i.ytimg.com/vi/x/hq.jpg"))
        #expect(BrowserMediaIngress.pinOriginal(other) == nil)
    }

    @Test func rejectsForeignAddresses() async {
        let reply = await BrowserMediaIngress.handle(op: "mediaSave", message: ["site": "youtube", "url": "https://example.com/watch?v=1"])
        #expect(reply.contains("\"ok\":false"))
    }
}
