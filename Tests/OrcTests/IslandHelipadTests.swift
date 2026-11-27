import AppKit
import Testing
@testable import Orc

@Suite struct IslandHelipadTests {
    private let notch = CGSize(width: 185, height: 32)
    /// A 1728 × 1117 screen with the full pad hanging from the top centre.
    private var fullPad: CGRect {
        let size = IslandDropZone.size(proximity: 1, armed: false, notch: notch)
        return CGRect(x: 864 - size.width / 2, y: 1117 - size.height, width: size.width, height: size.height)
    }

    @Test func distanceIsZeroInsideAndEuclideanOutside() {
        let rect = CGRect(x: 0, y: 0, width: 10, height: 10)
        #expect(IslandDropZone.distance(from: CGPoint(x: 5, y: 5), to: rect) == 0)
        #expect(IslandDropZone.distance(from: CGPoint(x: 13, y: 5), to: rect) == 3)
        #expect(IslandDropZone.distance(from: CGPoint(x: 13, y: 14), to: rect) == 5)
    }

    @Test func proximityRisesSmoothlyTowardsThePad() {
        let pad = fullPad
        let far = IslandDropZone.proximity(pointer: CGPoint(x: pad.midX, y: pad.minY - IslandDropZone.reach - 1), fullPad: pad)
        let edge = IslandDropZone.proximity(pointer: CGPoint(x: pad.midX, y: pad.minY - IslandDropZone.reach), fullPad: pad)
        let halfway = IslandDropZone.proximity(pointer: CGPoint(x: pad.midX, y: pad.minY - IslandDropZone.reach / 2), fullPad: pad)
        let at = IslandDropZone.proximity(pointer: CGPoint(x: pad.midX, y: pad.minY), fullPad: pad)
        let inside = IslandDropZone.proximity(pointer: CGPoint(x: pad.midX, y: pad.midY), fullPad: pad)
        #expect(far == 0)
        #expect(edge == 0)
        #expect(abs(halfway - 0.5) < 0.0001)
        #expect(at == 1)
        #expect(inside == 1)

        var last: CGFloat = -1
        for step in stride(from: IslandDropZone.reach, through: 0, by: -10) {
            let value = IslandDropZone.proximity(pointer: CGPoint(x: pad.midX, y: pad.minY - step), fullPad: pad)
            #expect(value >= last)
            last = value
        }
    }

    @Test func proximityCountsFromTheSidesToo() {
        let pad = fullPad
        let side = IslandDropZone.proximity(pointer: CGPoint(x: pad.maxX + 60, y: pad.midY), fullPad: pad)
        let below = IslandDropZone.proximity(pointer: CGPoint(x: pad.midX, y: pad.minY - 60), fullPad: pad)
        #expect(side > 0 && side < 1)
        #expect(abs(side - below) < 0.0001)
    }

    @Test func padGrowsFromTheNotchToFullAndSwellsWhenArmed() {
        let closed = IslandDropZone.size(proximity: 0, armed: false, notch: notch)
        let full = IslandDropZone.size(proximity: 1, armed: false, notch: notch)
        let armed = IslandDropZone.size(proximity: 1, armed: true, notch: notch)
        let clamped = IslandDropZone.size(proximity: 3, armed: false, notch: notch)
        #expect(closed == notch)
        #expect(full.width == IslandDropZone.padWidth)
        #expect(full.height == notch.height + IslandDropZone.padBody)
        #expect(armed.width == full.width + IslandDropZone.swell.width)
        #expect(armed.height == full.height + IslandDropZone.swell.height)
        #expect(clamped == full)
        // A wide notch still leaves room for the pad's content beside it.
        let wide = CGSize(width: 300, height: 38)
        #expect(IslandDropZone.size(proximity: 1, armed: false, notch: wide).width == 420)
    }

    @Test func padCatchesALittleOutsideItsEdge() {
        let pad = fullPad
        #expect(IslandDropZone.catches(pointer: CGPoint(x: pad.midX, y: pad.midY), fullPad: pad))
        #expect(IslandDropZone.catches(pointer: CGPoint(x: pad.midX, y: pad.minY - IslandDropZone.catchMargin + 1), fullPad: pad))
        #expect(!IslandDropZone.catches(pointer: CGPoint(x: pad.midX, y: pad.minY - IslandDropZone.catchMargin - 1), fullPad: pad))
        #expect(!IslandDropZone.catches(pointer: CGPoint(x: pad.maxX + 40, y: pad.midY), fullPad: pad))
    }

    @Test func acceptsMediaAndPDFsOnly() {
        func kind(_ name: String) -> String? { IslandDropZone.kind(of: URL(fileURLWithPath: "/tmp/\(name)")) }
        #expect(kind("photo.JPG") == "image")
        #expect(kind("shot.png") == "image")
        #expect(kind("live.heic") == "image")
        #expect(kind("clip.mov") == "video")
        #expect(kind("clip.mp4") == "video")
        #expect(kind("clip.mkv") == "video")
        #expect(kind("song.mp3") == "audio")
        #expect(kind("voice.m4a") == "audio")
        #expect(kind("doc.pdf") == "pdf")
        #expect(kind("notes.txt") == nil)
        #expect(kind("archive.zip") == nil)
        #expect(kind("Thing.app") == nil)
        #expect(kind("main.swift") == nil)
        #expect(kind("README") == nil)
        #expect(IslandDropZone.kind(of: URL(string: "https://example.com/a.png")!) == nil)
    }

    @Test func acceptedFilesKeepOrderAndLimit() {
        let urls = ["a.png", "b.txt", "c.mov", "d.mp3"].map { URL(fileURLWithPath: "/tmp/\($0)") }
        #expect(IslandDropZone.acceptedFiles(urls).map(\.lastPathComponent) == ["a.png", "c.mov", "d.mp3"])
        #expect(IslandDropZone.acceptedFiles(urls, limit: 2).map(\.lastPathComponent) == ["a.png", "c.mov"])
        #expect(IslandDropZone.acceptedFiles([]).isEmpty)
    }

    @Test func parkedFilesAreNamedAndTagged() {
        let params = IslandDropZone.libraryParams(for: URL(fileURLWithPath: "/tmp/Sunset at sea.jpg"))
        #expect(params["name"] as? String == "Sunset at sea.jpg")
        #expect(params["tags"] as? [String] == ["notch", "parked", "image"])
    }

    @Test func helipadShowsOnlyWhenNearOrLanding() {
        var pad = IslandHelipad(items: [.file(URL(fileURLWithPath: "/tmp/a.png"))])
        #expect(!pad.isShown)
        pad.proximity = 0.2
        #expect(pad.isShown)
        pad.proximity = 0
        pad.stage = .parked(count: 1)
        #expect(pad.isShown)
    }

    @MainActor @Test func readsBrowserLinksAndTitlesWithoutDuplicates() {
        let browser = NSPasteboardItem()
        browser.setString("https://example.com/a", forType: .URL)
        browser.setString("A", forType: .init("public.url-name"))
        let plain = NSPasteboardItem()
        plain.setString("https://example.com/b", forType: .string)
        let invalid = NSPasteboardItem()
        invalid.setString("file:///etc/passwd", forType: .string)
        #expect(IslandDropPasteboard.items(from: [browser, plain, browser, invalid]) == [
            .link(URL(string: "https://example.com/a")!, title: "A"),
            .link(URL(string: "https://example.com/b")!, title: nil)
        ])
    }

    @MainActor @Test func readsImageBytesOnlyOnDropAndPrefersThemToTheURL() {
        let image = NSPasteboardItem()
        let bytes = Data([1, 2, 3])
        image.setString("https://example.com/photo.png", forType: .URL)
        image.setData(bytes, forType: .png)
        #expect(IslandDropPasteboard.items(from: [image]) == [
            .media(name: "photo.png", mime: "image/png", kind: "image", bytes: nil)
        ])
        #expect(IslandDropPasteboard.items(from: [image], includeBytes: true) == [
            .media(name: "photo.png", mime: "image/png", kind: "image", bytes: bytes)
        ])
    }

    @MainActor @Test func dragCopiesGetReadableNames() {
        #expect(IslandShelfDrag.readableName("Sunset.jpg", storedExtension: "jpg") == "Sunset.jpg")
        #expect(IslandShelfDrag.readableName("Sunset", storedExtension: "jpg") == "Sunset.jpg")
        #expect(IslandShelfDrag.readableName("a/b:c.png", storedExtension: "png") == "a-b-c.png")
        #expect(IslandShelfDrag.readableName("  ", storedExtension: "mp4") == "file.mp4")
        #expect(IslandShelfDrag.readableName(".hidden", storedExtension: "png") == "file.hidden")
    }
}
