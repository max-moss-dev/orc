import Foundation
import Testing
@testable import Orc

@Suite struct SurfaceTests {
    private func decode(_ json: String) throws -> RuntimeWebAppManifest {
        try JSONDecoder().decode(RuntimeWebAppManifest.self, from: Data(json.utf8))
    }

    @Test func manifestWithoutSurfacesHasOnlyMain() throws {
        let manifest = try decode(#"{"id":"a","name":"A","entry":"app.html"}"#)
        #expect(manifest.surfaces == nil)
        #expect(manifest.entry(for: .main) == "app.html")
        #expect(manifest.surface(.island) == nil)
        #expect(manifest.surfaceList(on: .mac).map { $0["zone"] as? String } == ["main"])
    }

    @Test func islandSurfaceWithAndWithoutPage() throws {
        let native = try decode(#"{"id":"a","name":"A","surfaces":[{"zone":"island"}]}"#)
        #expect(native.surface(.island) != nil)
        #expect(native.entry(for: .island) == nil)

        let page = try decode(#"{"id":"a","name":"A","surfaces":[{"zone":"island","entry":"island.html","devices":["mac"]}]}"#)
        #expect(page.entry(for: .island) == "island.html")
        #expect(page.entry(for: .main) == "index.html")
    }

    @Test func surfacesFollowDevices() throws {
        let manifest = try decode(#"{"id":"a","name":"A","targets":["mac","ios"],"surfaces":[{"zone":"main","entry":"phone.html","devices":["ios"]},{"zone":"island","devices":["ios"]}]}"#)
        #expect(manifest.entry(for: .main, on: .mac) == "index.html")
        #expect(manifest.entry(for: .main, on: .ios) == "phone.html")
        #expect(manifest.surface(.island, on: .mac) == nil)
        #expect(manifest.surface(.island, on: .ios) != nil)
        // Not a target: no surfaces at all there.
        #expect(manifest.surface(.main, on: .android) == nil)
    }

    @Test func unknownZonesRoundTripAndUnsafeEntriesDrop() throws {
        let manifest = try decode(#"{"id":"a","name":"A","surfaces":[{"zone":"hologram","devices":["mac","toaster"]},{"zone":"island","entry":"../x.html"}]}"#)
        #expect(manifest.surfaces?.count == 1)
        #expect(manifest.surfaces?.first?.zone == "hologram")
        #expect(manifest.surfaces?.first?.devices == ["mac"])
        let again = try decode(String(decoding: try JSONEncoder().encode(manifest), as: UTF8.self))
        #expect(again == manifest)
    }

    @Test func windowsIsAKnownPlannedDevice() throws {
        let manifest = try decode(#"{"id":"a","name":"A","targets":["windows"]}"#)
        #expect(manifest.targets == [.mac, .windows])
        #expect(SurfaceZone.main.support(on: .windows) == .planned)
        #expect(SurfaceZone.island.support(on: .mac) == .supported)
        #expect(SurfaceZone.island.support(on: .ios) == .planned)
        #expect(SurfaceZone.island.support(on: .tv) == .none)
    }

    @Test func islandContentIsValidatedAndCut() throws {
        let content = try IslandContent(params: [
            "title": "  Focus  ", "trailing": "12:34:56:78:90", "progress": 1.7, "tint": "#ff8800",
            "actions": [["id": "pause", "title": "Pause"], ["id": "", "title": "x"], ["id": "a", "title": "b"], ["id": "c", "title": "d"], ["id": "e", "title": "f"]],
        ])
        #expect(content.title == "Focus")
        #expect(content.trailing == "12:34:56:78:")
        #expect(content.progress == 1)
        #expect(content.tint == "#ff8800")
        #expect(content.actions.map(\.id) == ["pause", "a"])
        #expect(throws: (any Error).self) { try IslandContent(params: ["subtitle": "only"]) }
        #expect(try IslandContent(params: ["title": "x", "tint": "red"]).tint == nil)
    }

    @Test func islandActionCanOpenTheApp() throws {
        let content = try IslandContent(params: ["title": "x", "actions": [["id": "show", "title": "Open", "open": true], ["id": "stop", "title": "Stop"]]])
        #expect(content.actions.map(\.opens) == [true, false])
    }
}
