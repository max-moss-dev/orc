import Foundation
import Testing
@testable import Orc

/// The instagram connector and public media links. No test touches the network or Instagram.
struct InstagramConnectorTests {
    private let account = "17841400000000001"
    private let image = "https://tunnel.example.com/m/abcdefghijklmnopqrstuvwxyz0123456789ABCDEFG/media.jpg"
    private let video = "https://tunnel.example.com/m/abcdefghijklmnopqrstuvwxyz0123456789ABCDEFG/media.mp4"

    private func write(_ method: String, _ path: String, _ body: Any?, accountID: String? = nil) throws {
        try ConnectorPolicy.check(connector: .instagram, access: .write, method: method, path: path, body: body,
                                  accountID: accountID ?? account)
    }

    @Test func connectorIsDeclaredAndPointsAtGraphAPI() throws {
        #expect(ConnectorID(rawValue: "instagram") == .instagram)
        #expect(ConnectorID.instagram.baseURL.absoluteString == "https://graph.facebook.com/v21.0")
        let json = #"{"schemaVersion": 1, "id": "planner", "name": "Planner", "connections": [{"id": "instagram", "access": "write"}]}"#
        let manifest = try JSONDecoder().decode(RuntimeWebAppManifest.self, from: Data(json.utf8))
        #expect(manifest.connections == [AppConnectionSpec(id: .instagram, access: .write)])
    }

    @Test func allowedWrites() throws {
        try write("POST", "/\(account)/media", ["image_url": image, "caption": "Hello #art"])
        try write("POST", "/\(account)/media", ["video_url": video, "media_type": "REELS", "caption": "Reel", "share_to_feed": true])
        try write("POST", "/\(account)/media", ["image_url": image, "is_carousel_item": true])
        try write("POST", "/\(account)/media", ["video_url": video, "media_type": "VIDEO", "is_carousel_item": true])
        try write("POST", "/\(account)/media", ["media_type": "CAROUSEL", "children": "111,222,333", "caption": "Set"])
        try write("POST", "/\(account)/media", ["media_type": "CAROUSEL", "children": ["111", 222]])
        try write("POST", "/\(account)/media_publish", ["creation_id": "998877"])
        // GET (container status, account fields) stays open to read access.
        try ConnectorPolicy.check(connector: .instagram, access: .read, method: "GET", path: "/998877", body: nil)
    }

    @Test func everythingElseIsRefused() {
        let long = String(repeating: "a", count: ConnectorPolicy.instagramCaptionLimit + 1)
        let denied: [(String, String, Any?)] = [
            // Other methods, paths and accounts.
            ("DELETE", "/998877", nil),
            ("POST", "/998877/comments", ["message": "hi"]),
            ("POST", "/\(account)/media_publish/extra", ["creation_id": "1"]),
            ("POST", "/\(account)", ["biography": "x"]),
            ("POST", "/me/media", ["image_url": image]),
            ("POST", "/17841499999999999/media", ["image_url": image]),
            ("PUT", "/\(account)/media", ["image_url": image]),
            // Bodies.
            ("POST", "/\(account)/media", nil),
            ("POST", "/\(account)/media", "image_url=x"),
            ("POST", "/\(account)/media", [:] as [String: Any]),
            ("POST", "/\(account)/media", ["image_url": "http://tunnel.example.com/a.jpg"]),
            ("POST", "/\(account)/media", ["image_url": "file:///Users/me/a.jpg"]),
            ("POST", "/\(account)/media", ["image_url": "https://user:pw@tunnel.example.com/a.jpg"]),
            ("POST", "/\(account)/media", ["image_url": image, "video_url": video, "media_type": "REELS"]),
            ("POST", "/\(account)/media", ["image_url": image, "access_token": "x"]),
            ("POST", "/\(account)/media", ["image_url": image, "user_tags": "[]"]),
            ("POST", "/\(account)/media", ["image_url": image, "media_type": "STORIES"]),
            ("POST", "/\(account)/media", ["image_url": image, "caption": long]),
            ("POST", "/\(account)/media", ["image_url": image, "caption": 5]),
            ("POST", "/\(account)/media", ["image_url": image, "is_carousel_item": "yes"]),
            ("POST", "/\(account)/media", ["video_url": video]),
            ("POST", "/\(account)/media", ["video_url": video, "media_type": "VIDEO"]),
            ("POST", "/\(account)/media", ["image_url": image, "children": "1,2"]),
            ("POST", "/\(account)/media", ["media_type": "CAROUSEL", "children": "111"]),
            ("POST", "/\(account)/media", ["media_type": "CAROUSEL", "children": (1...11).map(String.init).joined(separator: ",")]),
            ("POST", "/\(account)/media", ["media_type": "CAROUSEL", "children": "1,abc"]),
            ("POST", "/\(account)/media", ["media_type": "CAROUSEL", "children": "1,2", "image_url": image]),
            ("POST", "/\(account)/media_publish", ["creation_id": "1", "caption": "x"]),
            ("POST", "/\(account)/media_publish", ["creation_id": "abc"]),
            ("POST", "/\(account)/media_publish", [:] as [String: Any]),
        ]
        for (method, path, body) in denied {
            #expect(throws: ConnectorPolicy.Denied.self, "\(method) \(path) \(String(describing: body))") {
                try write(method, path, body)
            }
        }
        // Read access never writes.
        #expect(throws: ConnectorPolicy.Denied.self) {
            try ConnectorPolicy.check(connector: .instagram, access: .read, method: "POST", path: "/\(account)/media_publish",
                                      body: ["creation_id": "1"], accountID: account)
        }
    }

    @Test func formBodyEncodesSafely() {
        let body = ConnectorPolicy.formBody(["caption": "Hi & bye #art=1", "is_carousel_item": true, "children": ["1", 2], "image_url": image])
        let text = String(decoding: body, as: UTF8.self)
        #expect(text == "caption=Hi%20%26%20bye%20%23art%3D1&children=1%2C2&image_url=" + image.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-._~")))! + "&is_carousel_item=true")
    }

    @Test func tokenNeverReachesTheApp() {
        let token = "EAAGsecretTOKEN123+/="
        // Graph paging links carry the token in their query.
        let response = #"{"data":[],"paging":{"next":"https://graph.facebook.com/v21.0/1/media?access_token=EAAGsecretTOKEN123%2B%2F%3D&after=x","raw":"EAAGsecretTOKEN123+/="}}"#
        let clean = String(decoding: ConnectorPolicy.redact(Data(response.utf8), secret: token), as: UTF8.self)
        #expect(!clean.contains("EAAGsecret"))
        #expect(clean.contains("access_token=[token]&after=x"))
        // An app cannot slip its own token in through the query.
        #expect(ConnectorPolicy.queryItems(["fields": "id,username", "access_token": "x", "ACCESS_TOKEN": "y"]).map(\.name) == ["fields"])
        // Status has the account and username, not the token.
        let account = ConnectorService.Account(token: token, organizationID: "17841400000000001", connectedAt: Date(),
                                               username: "studio", publicBaseURL: "https://t.example.com")
        let status = ConnectorService.instagramStatus(account, access: .write, approved: true)
        #expect(status["accountId"] as? String == "17841400000000001")
        #expect(status["username"] as? String == "studio")
        #expect(status["publicUrls"] as? Bool == true)
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: status), as: UTF8.self)
        #expect(!json.contains("EAAG"))
        #expect(!json.contains("t.example.com"))
    }
}

struct MediaShareRegistryTests {
    private func share(_ token: String, owner: String = "planner", media: String = "m1", expires: Date) -> MediaShareRegistry.Share {
        .init(token: token, owner: owner, mediaID: media, file: URL(fileURLWithPath: "/tmp/x.jpg"), mime: "image/jpeg",
              expiresAt: expires, temporary: false)
    }

    @Test func tokensAreLongAndRandom() {
        let a = MediaShareRegistry.newToken(), b = MediaShareRegistry.newToken()
        #expect(a != b)
        #expect(a.count == 43)
        #expect(a.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil)
    }

    @Test func linksExpireAndCloseByOwner() throws {
        let now = Date()
        var registry = MediaShareRegistry()
        try registry.add(share("t1", expires: now.addingTimeInterval(60)))
        try registry.add(share("t2", media: "m2", expires: now.addingTimeInterval(60)))
        try registry.add(share("t3", owner: "other", expires: now.addingTimeInterval(-1)))
        #expect(registry.share(for: "t1", now: now)?.mediaID == "m1")
        #expect(registry.share(for: "t3", now: now) == nil)
        #expect(registry.share(for: "nope", now: now) == nil)
        #expect(registry.share(for: "t1", now: now.addingTimeInterval(61)) == nil)
        #expect(registry.removeExpired(now: now).map(\.token) == ["t3"])
        #expect(registry.remove(owner: "planner", mediaID: "m2").map(\.token) == ["t2"])
        #expect(registry.remove(owner: "planner").map(\.token) == ["t1"])
        #expect(registry.isEmpty)
    }

    @Test func perAppLimit() throws {
        var registry = MediaShareRegistry()
        let later = Date().addingTimeInterval(60)
        for i in 0..<MediaShareRegistry.maxPerApp { try registry.add(share("t\(i)", media: "m\(i)", expires: later)) }
        #expect(throws: MediaShareRegistry.Refused.self) { try registry.add(share("tx", expires: later)) }
        try registry.add(share("ty", owner: "other", expires: later))
    }

    @Test func onlyTokenPathsAreServed() {
        let token = "abcdefghijklmnopqrstuvwxyz0123456789ABCDEFG"
        #expect(MediaShareRegistry.route("GET /m/\(token)/media.jpg HTTP/1.1")?.token == token)
        #expect(MediaShareRegistry.route("HEAD /m/\(token)/media.mp4 HTTP/1.1")?.method == "HEAD")
        for line in ["GET / HTTP/1.1", "GET /m/\(token) HTTP/1.1", "GET /m/short/media.jpg HTTP/1.1",
                     "GET /m/\(token)/../../index.json HTTP/1.1", "GET /m/\(token)/secret.png HTTP/1.1",
                     "GET /files/\(token)/media.jpg HTTP/1.1", "GET /m/\(token)/media.jpg?x=1 HTTP/1.1", "garbage"] {
            #expect(MediaShareRegistry.route(line) == nil, "\(line)")
        }
    }

    @Test func tunnelAddressMustBeHTTPS() {
        #expect(MediaShareRegistry.cleanBase(" https://a.trycloudflare.com/ ") == "https://a.trycloudflare.com")
        #expect(MediaShareRegistry.cleanBase("https://example.com/orc") == "https://example.com/orc")
        for bad in ["http://a.com", "https://", "https://u:p@a.com", "https://a.com/?x=1", "ftp://a.com", "a.com", "https://a .com"] {
            #expect(MediaShareRegistry.cleanBase(bad) == nil, "\(bad)")
        }
        #expect(MediaShareRegistry.publicURL(base: "https://a.com", token: "T", fileExtension: "jpg") == "https://a.com/m/T/media.jpg")
    }
}
