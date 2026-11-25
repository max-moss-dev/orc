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

    @Test func launcherHeightIncludesRowsAndStopsAtThePageLimit() {
        #expect(IslandGeometry.launcherHeight(0) == IslandGeometry.emptyHeight)
        #expect(IslandGeometry.launcherHeight(4) == IslandGeometry.launcherHeight(1))
        #expect(IslandGeometry.launcherHeight(5) > IslandGeometry.launcherHeight(4))
        #expect(IslandGeometry.launcherHeight(100) == IslandGeometry.maxPageHeight)
    }

    @Test @MainActor func aSupersededFlightCannotReleaseTheNewerHold() {
        let service = IslandService.shared
        let appID = UUID()
        let old = service.holdForFlight(appID)
        let current = service.holdForFlight(appID)

        #expect(!service.releaseFlight(appID, token: old))
        #expect(service.isCurrentFlight(appID, token: current))
        #expect(service.releaseFlight(appID, token: current))
        #expect(!service.releaseFlight(appID, token: current))
    }

    @Test func activityStatusSharesAnIconAndTint() throws {
        let warning = try IslandContent(params: [
            "level": "attention", "title": "High CPU", "icon": "exclamationmark.triangle.fill", "tint": "#F28780",
        ])
        #expect(warning.displayStatus == .warning)
        #expect(warning.displayTint == IslandContent.Status.warning.tint)
        #expect(warning.displayIcon == "exclamationmark.triangle.fill")

        let completed = try IslandContent(params: ["title": "Finished", "status": "success"])
        #expect(completed.displayTint == IslandContent.Status.success.tint)
        #expect(completed.displayIcon == "checkmark.circle.fill")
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

    @Test func mediaStyleKeepsSafeArtworkOnly() throws {
        let media = try IslandContent(params: ["style": "media", "image": "https://i.ytimg.com/a.jpg", "playing": false])
        #expect(media.style == .media)
        #expect(media.image == "https://i.ytimg.com/a.jpg")
        #expect(media.playing == false)
        #expect(try IslandContent(params: ["title": "x", "style": "hologram"]).style == .status)
        for unsafe in ["http://x/a.jpg", "file:///etc/passwd", "data:image/svg+xml;base64,AA==", "/Users/a.png"] {
            #expect(try IslandContent(params: ["title": "x", "image": unsafe]).image == nil)
        }
        #expect(try IslandContent(params: ["image": "data:image/png;base64,AA=="]).image != nil)
        let huge = "data:image/png;base64," + String(repeating: "A", count: IslandContent.maxImageLength)
        #expect(try IslandContent(params: ["title": "x", "image": huge]).image == nil)
    }

    @Test func liveTimeCountsDownAndUp() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let ms = now.timeIntervalSince1970 * 1000
        let down = try IslandContent(params: ["endsAt": ms + 65_500, "trailing": "ignored"])
        #expect(down.ticks)
        #expect(down.trailingText(at: now) == "1:06")
        #expect(down.trailingText(at: now.addingTimeInterval(120)) == "0:00")
        let up = try IslandContent(params: ["title": "Task", "startedAt": ms - 3_723_900])
        #expect(up.trailingText(at: now) == "1:02:03")
        let both = try IslandContent(params: ["title": "x", "endsAt": ms + 1000, "startedAt": ms])
        #expect(both.startedAt == nil)
        #expect(try IslandContent(params: ["title": "x", "trailing": "3:42"]).trailingText(at: now) == "3:42")
    }

    @Test func levelsAndKeys() throws {
        #expect(try IslandContent(params: ["title": "x"]).level == .live)
        #expect(try IslandContent(params: ["title": "x", "level": "attention"]).level == .attention)
        #expect(try IslandContent(params: ["title": "x", "level": "urgent!!"]).level == .live)
        #expect(IslandContent.key(from: [:]) == "main")
        #expect(IslandContent.key(from: ["id": "  "]) == "main")
        #expect(IslandContent.key(from: ["id": " session-2 "]) == "session-2")
        #expect(IslandContent.key(from: ["id": String(repeating: "a", count: 100)]).count == 60)
    }

    @Test func overviewGrowsWithRowsAndProgress() throws {
        let plain = try IslandContent(params: ["title": "Done"])
        let moving = try IslandContent(params: ["title": "Song", "progress": 0.3])
        let one = IslandGeometry.overviewHeight([plain])
        #expect(IslandGeometry.overviewHeight([moving]) == one + IslandGeometry.overviewProgress)
        #expect(IslandGeometry.overviewHeight([plain, plain]) == one + IslandGeometry.overviewRow + IslandGeometry.overviewSpacing)
        #expect(IslandGeometry.overviewHeight([]) < one + IslandGeometry.overviewRow)
    }
}
