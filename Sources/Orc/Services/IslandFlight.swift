import AppKit
import QuartzCore
import SwiftUI
import WebKit

/// `orc.island.fly(rect)`: a picture of part of the app page lifts off, flies along a curve into the notch and melts
/// into it, wherever the Orc window sits (another screen included). Drawn in a click-through panel above everything,
/// in screen coordinates, so it does not depend on the page or the window.
@MainActor
enum IslandFlight {
    private static var panels: [NSPanel] = []

    /// `pageRect` is in CSS pixels of the page's viewport. The app's island updates were held when the call arrived
    /// (`IslandService.holdForFlight`); they are let go as the card lands, so the island grows into the status the
    /// card turns into. Returns false when nothing flew: the island is off, the page is not on screen, or the rect is
    /// outside the page (the held updates are applied at once then).
    @discardableResult
    static func fly(from webView: WKWebView, appID: UUID, pageRect: CGRect) async -> Bool {
        let service = IslandService.shared
        guard IslandController.shared.isShowing,
              let window = webView.window, window.isVisible, window.occlusionState.contains(.visible),
              !window.isMiniaturized, panels.count < 3 else { service.releaseFlight(appID); return false }
        let zoom = webView.pageZoom * webView.magnification
        var viewRect = CGRect(x: pageRect.minX * zoom, y: pageRect.minY * zoom,
                              width: pageRect.width * zoom, height: pageRect.height * zoom)
        if !webView.isFlipped { viewRect.origin.y = webView.bounds.height - viewRect.maxY }
        viewRect = viewRect.intersection(webView.bounds)
        guard !viewRect.isNull, viewRect.width >= 4, viewRect.height >= 4 else { service.releaseFlight(appID); return false }

        let config = WKSnapshotConfiguration()
        config.rect = viewRect
        let image: NSImage? = await withCheckedContinuation { done in
            webView.takeSnapshot(with: config) { image, _ in done.resume(returning: image) }
        }
        // The window may have moved or closed while the snapshot was taken.
        guard let image, let window = webView.window else { service.releaseFlight(appID); return false }
        let source = window.convertToScreen(webView.convert(viewRect, to: nil))
        // The app sends its new status right after the fly call; the landing shape depends on it.
        await service.waitForHeldUpdate(appID, timeout: 0.25)
        let landing = service.flightLanding(for: appID, in: AppStore.shared)
        let geometry = service.geometry
        let island = landing.rect
        let top = max(0, geometry.screenFrame.maxY - island.maxY) + landing.radius
        // The status the card becomes, drawn at the size it lands at.
        var face: CGImage?
        if let activity = landing.activity {
            let renderer = ImageRenderer(content: IslandFlightFace(activity: activity, banner: landing.banner, size: island.size,
                                                                 notch: geometry.notch, top: top))
            renderer.scale = window.backingScaleFactor
            face = renderer.cgImage
        }
        animate(image: image, face: face, from: source, to: island, top: top, radius: landing.radius,
                lifted: landing.banner, scale: window.backingScaleFactor) {
            service.releaseFlight(appID)
        }
        return true
    }

    /// How long before the card lands the island starts growing under it: about the time its spring needs to get
    /// there, so the two meet.
    private static let releaseLead: CFTimeInterval = 0.3

    /// A layer that fills the card from its bottom-left corner, so a size animation on it follows the card's.
    private static func fill(_ layer: CALayer, size: CGSize) -> CALayer {
        layer.anchorPoint = .zero
        layer.position = .zero
        layer.bounds = CGRect(origin: .zero, size: size)
        return layer
    }

    private static func animate(image: NSImage, face: CGImage?, from source: CGRect, to island: CGRect, top: CGFloat,
                                radius: CGFloat, lifted: Bool, scale: CGFloat, release: @escaping () -> Void) {
        // The card ends as the island's body; its top runs on past the screen's top edge so its upper corners never show.
        let landingRect = CGRect(x: island.minX, y: island.minY, width: island.width, height: island.height + top)
        let margin: CGFloat = 120
        let frame = source.union(landingRect).insetBy(dx: -margin, dy: -margin)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        // Above the island panel (mainMenu + 3): the card covers the island while it grows, then gives way to it.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 4)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let root = NSView(frame: CGRect(origin: .zero, size: frame.size))
        root.wantsLayer = true
        panel.contentView = root
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()
        panels.append(panel)

        // Panel-local points (layer y grows upward, like the screen).
        let start = source.offsetBy(dx: -frame.minX, dy: -frame.minY)
        let end = landingRect.offsetBy(dx: -frame.minX, dy: -frame.minY)

        // The card: shadow outside; inside, clipped to its rounded shape, the row's picture, and over it the island
        // status it turns into (or plain black when the island stays as it is). Every layer takes the same size
        // animation, so the picture and the status reshape with the card instead of sitting at one size.
        let card = CALayer()
        card.bounds = CGRect(origin: .zero, size: end.size)
        card.position = CGPoint(x: end.midX, y: end.midY)
        card.shadowColor = NSColor.black.cgColor
        card.shadowOpacity = lifted ? 0.45 : 0
        card.shadowRadius = 14
        card.shadowOffset = CGSize(width: 0, height: -6)
        let clip = fill(CALayer(), size: end.size)
        clip.cornerRadius = radius
        clip.cornerCurve = .continuous
        clip.masksToBounds = true
        clip.backgroundColor = NSColor.black.cgColor
        let picture = fill(CALayer(), size: end.size)
        picture.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        picture.contentsGravity = .resizeAspectFill
        picture.contentsScale = scale
        picture.opacity = 0
        let status = fill(CALayer(), size: end.size)
        status.backgroundColor = NSColor.black.cgColor
        status.contents = face
        status.contentsGravity = .resizeAspect
        status.contentsScale = scale
        clip.addSublayer(picture)
        clip.addSublayer(status)
        card.addSublayer(clip)
        root.layer?.addSublayer(card)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let duration: CFTimeInterval = 0.8
        let finish = {
            // The island has grown under the card: the card melts away and leaves it.
            CATransaction.begin()
            CATransaction.setCompletionBlock { close(panel) }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = 0.2
            fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
            card.opacity = 0
            card.add(fade, forKey: "melt")
            CATransaction.commit()
        }
        if reduceMotion {
            // No flight: the status appears in the island, with the sound.
            card.opacity = 0
            release()
            IslandFlightSound.play()
            close(panel)
            return
        }

        CATransaction.begin()
        CATransaction.setCompletionBlock(finish)
        // Path: a small lift, then a sweep that comes up into the notch from below.
        let from = CGPoint(x: start.midX, y: start.midY), target = CGPoint(x: end.midX, y: end.midY)
        let path = CGMutablePath()
        path.move(to: from)
        let climb = target.y - from.y
        path.addCurve(to: target,
                      control1: CGPoint(x: from.x + (target.x - from.x) * 0.1, y: from.y + max(60, climb * 0.35)),
                      control2: CGPoint(x: target.x, y: target.y - max(90, climb * 0.45)))
        let move = CAKeyframeAnimation(keyPath: "position")
        move.path = path
        move.calculationMode = .paced
        move.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.2, 1)
        move.beginTime = 0.1
        move.duration = duration - 0.1
        move.fillMode = .backwards

        let lift = CAKeyframeAnimation(keyPath: "transform.scale")
        lift.values = [1, 1.06, 1]
        lift.keyTimes = [0, 0.13, 0.4]
        lift.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]

        let tilt = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        tilt.values = [0, (target.x < from.x ? 1 : -1) * 0.05, 0]
        tilt.keyTimes = [0, 0.45, 0.9]

        let shadow = CAKeyframeAnimation(keyPath: "shadowOpacity")
        shadow.values = [0.3, 0.5, lifted ? 0.45 : 0]
        shadow.keyTimes = [0, 0.2, 1]

        // The shape morphs all the way: the row's rectangle narrows and rounds into a pill as it flies, and the pill
        // stretches into the island in the last stretch, with a little overshoot.
        let pill = CGSize(width: min(max(start.width * 0.55, island.width * 0.75), start.width),
                          height: max(island.height * 0.75, min(start.height, 40)))
        let sizes = [start.size, start.size, pill, end.size].map { NSValue(size: $0) }
        let sizeTimes: [NSNumber] = [0, 0.12, 0.6, 1]
        let sizeCurves = [CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeInEaseOut),
                          CAMediaTimingFunction(controlPoints: 0.3, 0, 0.25, 1.2)]
        func resize() -> CAKeyframeAnimation {
            let size = CAKeyframeAnimation(keyPath: "bounds.size")
            size.values = sizes
            size.keyTimes = sizeTimes
            size.timingFunctions = sizeCurves
            size.duration = duration
            return size
        }

        let group = CAAnimationGroup()
        group.animations = [move, lift, resize(), tilt, shadow]
        group.duration = duration
        card.add(group, forKey: "flight")
        picture.add(resize(), forKey: "size")
        status.add(resize(), forKey: "size")

        let round = CAKeyframeAnimation(keyPath: "cornerRadius")
        round.values = [8, 8, pill.height / 2, pill.height / 2, radius]
        round.keyTimes = [0, 0.1, 0.5, 0.75, 1]
        round.duration = duration
        let clipGroup = CAAnimationGroup()
        clipGroup.animations = [round, resize()]
        clipGroup.duration = duration
        clip.add(clipGroup, forKey: "shape")

        // The task's own look gives way to the island's halfway, while it is a pill.
        let showPicture = CAKeyframeAnimation(keyPath: "opacity")
        showPicture.values = [1, 1, 0]
        showPicture.keyTimes = [0, 0.3, 0.6]
        showPicture.duration = duration
        picture.add(showPicture, forKey: "fade")
        let showStatus = CAKeyframeAnimation(keyPath: "opacity")
        showStatus.values = [0, 0, 1]
        showStatus.keyTimes = [0, 0.32, 0.6]
        showStatus.duration = duration
        status.add(showStatus, forKey: "fade")
        CATransaction.commit()

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64((duration - releaseLead) * 1_000_000_000))
            release()
            // Timed so the sound's thump falls on the moment the card meets the notch.
            try? await Task.sleep(nanoseconds: UInt64((releaseLead - IslandFlightSound.lead) * 1_000_000_000))
            IslandFlightSound.play()
        }
    }

    private static func close(_ panel: NSPanel) {
        panel.orderOut(nil)
        panels.removeAll { $0 === panel }
    }
}
