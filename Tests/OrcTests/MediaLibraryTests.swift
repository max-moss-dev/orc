import Foundation
import Testing
@testable import Orc

@MainActor
struct MediaLibraryTests {
    private func library() -> MediaLibrary {
        MediaLibrary(root: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("orc-media-\(UUID().uuidString)", isDirectory: true))
    }

    private func png(_ text: String = "pixels") -> String {
        "data:image/png;base64," + Data(text.utf8).base64EncodedString()
    }

    @Test func putListGetRoundTrip() throws {
        let lib = library()
        let put = try lib.put(params: ["data": png(), "name": "cat.png", "tags": ["Pets", "pets", " cute "]], appID: "a")
        let item = try #require(put["item"] as? [String: Any])
        #expect(item["kind"] as? String == "image")
        #expect(item["tags"] as? [String] == ["pets", "cute"])
        let id = try #require(item["id"] as? String)
        #expect((try lib.list(params: ["kind": "image"]))["total"] as? Int == 1)
        #expect((try lib.list(params: ["tag": "cute"]))["total"] as? Int == 1)
        #expect((try lib.list(params: ["kind": "video"]))["total"] as? Int == 0)
        let got = try lib.get(params: ["id": id])
        #expect(got["dataURL"] as? String == png())
    }

    @Test func sameContentIsStoredOnceAndMergesTags() throws {
        let lib = library()
        _ = try lib.put(params: ["data": png(), "tags": ["a"]], appID: "one")
        let again = try lib.put(params: ["data": png(), "tags": ["b"]], appID: "two")
        #expect(again["duplicate"] as? Bool == true)
        #expect((again["item"] as? [String: Any])?["tags"] as? [String] == ["a", "b"])
        #expect((try lib.list(params: [:]))["total"] as? Int == 1)
    }

    @Test func survivesANewInstance() throws {
        let lib = library()
        let id = try #require((try lib.put(params: ["data": png()], appID: "a")["item"] as? [String: Any])?["id"] as? String)
        let reopened = MediaLibrary(root: lib.root)
        #expect((try reopened.get(params: ["id": id]))["dataURL"] as? String == png())
    }

    @Test func onlyTheOwnerChangesOrDeletes() throws {
        let lib = library()
        let id = try #require((try lib.put(params: ["data": png()], appID: "owner")["item"] as? [String: Any])?["id"] as? String)
        #expect(throws: MediaLibrary.LibraryError.self) { try lib.delete(params: ["id": id], appID: "other") }
        #expect(throws: MediaLibrary.LibraryError.self) { try lib.update(params: ["id": id, "name": "x"], appID: "other") }
        _ = try lib.update(params: ["id": id, "name": "new.png"], appID: "owner")
        _ = try lib.delete(params: ["id": id], appID: "owner")
        #expect(throws: MediaLibrary.LibraryError.self) { try lib.get(params: ["id": id]) }
    }

    @Test func rejectsBadInputAndUnsafeNames() throws {
        let lib = library()
        #expect(throws: MediaLibrary.LibraryError.self) { try lib.put(params: [:], appID: "a") }
        #expect(throws: MediaLibrary.LibraryError.self) { try lib.put(params: ["data": "data:image/png,raw"], appID: "a") }
        #expect(throws: MediaLibrary.LibraryError.self) { try lib.put(params: ["data": "!!!"], appID: "a") }
        #expect(MediaLibrary.cleanName("../../etc/passwd", mime: "text/plain") == "passwd")
        #expect(MediaLibrary.cleanName("..", mime: "image/png") == "file.png")
        let item = MediaItem(id: "x", name: "a.b/../c.p?g", mime: "image/png", kind: "image", bytes: 1, sha256: "", createdAt: Date(), app: "a", tags: [])
        #expect(!MediaLibrary.storedName(for: item).contains("/"))
    }

    private func id(_ result: [String: Any]) throws -> String {
        try #require((result["item"] as? [String: Any])?["id"] as? String)
    }

    @Test func linksStoreUrlTitleAndThumbnail() throws {
        let lib = library()
        let thumb = "data:image/jpeg;base64," + Data("jpg".utf8).base64EncodedString()
        let added = try lib.addLink(params: ["url": "https://example.com/a?b=1", "title": "Moodboard", "thumbnail": thumb, "tags": ["Ref"], "note": "for later"], appID: "a")
        let item = try #require(added["item"] as? [String: Any])
        #expect(item["kind"] as? String == "link")
        #expect(item["url"] as? String == "https://example.com/a?b=1")
        #expect(item["name"] as? String == "Moodboard")
        #expect(item["hasThumbnail"] as? Bool == true)
        let got = try lib.get(params: ["id": try id(added)])
        #expect(got["dataURL"] as? String == thumb)
        // The same address is stored once.
        #expect(try lib.addLink(params: ["url": "https://example.com/a?b=1"], appID: "b")["duplicate"] as? Bool == true)
        #expect((try lib.list(params: ["kind": "link"]))["total"] as? Int == 1)
        #expect((try lib.list(params: ["query": "example.com"]))["total"] as? Int == 1)
        // Without a title the host is used; without a picture there is no dataURL.
        let bare = try lib.addLink(params: ["url": "https://other.org/x"], appID: "a")
        #expect((bare["item"] as? [String: Any])?["name"] as? String == "other.org")
        #expect(try lib.get(params: ["id": try id(bare)])["dataURL"] == nil)
    }

    @Test func linksRejectUnsafeAddressesAndBigThumbnails() throws {
        let lib = library()
        for bad in ["javascript:alert(1)", "file:///etc/passwd", "ftp://x.org", "not a url", "", "https://"] {
            #expect(throws: MediaLibrary.LibraryError.self) { try lib.addLink(params: ["url": bad], appID: "a") }
        }
        let huge = "data:image/png;base64," + Data(count: MediaLibrary.maxThumbBytes + 1).base64EncodedString()
        #expect(throws: MediaLibrary.LibraryError.self) { try lib.addLink(params: ["url": "https://a.org", "thumbnail": huge], appID: "a") }
        #expect(throws: MediaLibrary.LibraryError.self) { try lib.addLink(params: ["url": "https://a.org", "thumbnail": "data:text/plain;base64,aGk="], appID: "a") }
    }

    @Test func linkCanBeEditedAndDeletedWithItsThumbnail() throws {
        let lib = library()
        let thumb = "data:image/png;base64," + Data("p".utf8).base64EncodedString()
        let added = try lib.addLink(params: ["url": "https://a.org", "thumbnail": thumb], appID: "app")
        let linkID = try id(added)
        let model = try #require(try lib.list(params: [:])["items"] as? [[String: Any]])
        #expect(model.count == 1)
        _ = try lib.update(params: ["id": linkID, "url": "https://b.org/new", "name": "New title", "note": "n", "thumbnail": NSNull()], appID: "app")
        let after = try lib.get(params: ["id": linkID])
        #expect((after["item"] as? [String: Any])?["url"] as? String == "https://b.org/new")
        #expect(after["dataURL"] == nil)
        #expect(throws: MediaLibrary.LibraryError.self) { try lib.update(params: ["id": linkID, "url": "https://c.org"], appID: "stranger") }
        _ = try lib.delete(params: ["id": linkID], appID: "app")
        #expect((try lib.list(params: [:]))["total"] as? Int == 0)
    }

    @Test func groupsHoldItemsAndLinksAndSurviveReload() throws {
        let lib = library()
        let image = try id(try lib.put(params: ["data": png()], appID: "a"))
        let link = try id(try lib.addLink(params: ["url": "https://a.org"], appID: "a"))
        let group = try #require(try lib.createCollection(params: ["name": "Characters", "tint": "rose"])["collection"] as? [String: Any])
        let groupID = try #require(group["id"] as? String)
        #expect(group["tint"] as? String == "rose")
        let filled = try #require(try lib.setMembership(params: ["id": groupID, "itemIds": [image, link], "included": true])["collection"] as? [String: Any])
        #expect(filled["count"] as? Int == 2)
        #expect((filled["covers"] as? [String]) == [image])
        #expect((try lib.list(params: ["collectionId": groupID]))["total"] as? Int == 2)
        #expect((try lib.list(params: ["collectionId": groupID, "kind": "link"]))["total"] as? Int == 1)
        _ = try lib.renameCollection(params: ["id": groupID, "name": "Cast", "tint": "sky"])
        let reopened = MediaLibrary(root: lib.root)
        let all = try #require(try reopened.listCollections(params: [:])["collections"] as? [[String: Any]])
        #expect(all.first?["name"] as? String == "Cast")
        #expect(all.first?["tint"] as? String == "sky")
        #expect(all.first?["count"] as? Int == 2)
        // Removing an item from the library takes it out of the group, removing the group keeps the items.
        _ = try reopened.delete(params: ["id": image], appID: "a")
        #expect((try reopened.listCollections(params: [:])["collections"] as? [[String: Any]])?.first?["count"] as? Int == 1)
        _ = try reopened.deleteCollection(params: ["id": groupID])
        #expect((try reopened.list(params: [:]))["total"] as? Int == 1)
    }

    @Test func groupNamesAndTintsAreChecked() throws {
        let lib = library()
        _ = try lib.createCollection(params: ["name": "Cast"])
        #expect(throws: MediaLibrary.LibraryError.self) { try lib.createCollection(params: ["name": "cast"]) }
        #expect(throws: MediaLibrary.LibraryError.self) { try lib.createCollection(params: ["name": "  "]) }
        #expect(throws: MediaLibrary.LibraryError.self) { try lib.createCollection(params: ["name": "Ok", "tint": "neon"]) }
        let missing = try #require((try lib.listCollections(params: [:])["collections"] as? [[String: Any]])?.first?["id"] as? String)
        #expect(throws: MediaLibrary.LibraryError.self) { try lib.renameCollection(params: ["id": missing]) }
        #expect(throws: MediaLibrary.LibraryError.self) { try lib.setMembership(params: ["id": missing, "itemId": "nope", "included": true]) }
    }

    @Test func notesAreStoredAndTrimmed() throws {
        let lib = library()
        let item = try #require(try lib.put(params: ["data": png(), "note": "  a red fox  "], appID: "a")["item"] as? [String: Any])
        #expect(item["note"] as? String == "a red fox")
        #expect((try lib.list(params: ["query": "fox"]))["total"] as? Int == 1)
    }

    @Test func parsesLinkPreviewHTML() {
        let html = #"""
        <html><head><title> Fallback &amp; title </title>
        <meta property="og:title" content="Nice &quot;page&quot;"><meta content='/pic.png' property='og:image'>
        <meta name="twitter:title" content="no"></head></html>
        """#
        let metas = MediaLibrary.htmlMetaTags(html)
        #expect(MediaLibrary.decodeEntities(metas["og:title"] ?? "") == "Nice \"page\"")
        #expect(metas["og:image"] == "/pic.png")
        #expect(MediaLibrary.htmlTitle(html) == "Fallback &amp; title")
        #expect(!MediaLibrary.isPublicHost("localhost") && !MediaLibrary.isPublicHost("192.168.1.4") && !MediaLibrary.isPublicHost("172.20.0.1"))
        #expect(MediaLibrary.isPublicHost("example.com") && MediaLibrary.isPublicHost("172.32.0.1"))
    }
}
