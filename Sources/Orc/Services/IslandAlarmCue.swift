import AppKit
import SwiftUI

/// A click-through window keeps menu bar lighting independent of island hit testing.
@MainActor
final class IslandAlarmCue {
    nonisolated fileprivate static let lightDuration: TimeInterval = 3.2

    private var light: NSPanel?
    private let chime = NSSound(named: "Glass")

    func install(service: IslandService, store: AppStore, below island: NSPanel) {
        let panel = NSPanel(contentRect: frame(for: service.geometry),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: island.level.rawValue - 1)
        panel.collectionBehavior = island.collectionBehavior
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        let host = NSHostingView(rootView: MenuBarWave(service: service, store: store)
            .frame(maxWidth: .infinity, maxHeight: .infinity))
        host.sizingOptions = []
        panel.contentView = host
        panel.setFrame(frame(for: service.geometry), display: true)
        panel.orderFrontRegardless()
        light = panel
    }

    func refresh(geometry: IslandGeometry) {
        let frame = frame(for: geometry)
        if let light, light.frame != frame { light.setFrame(frame, display: true) }
    }

    private func frame(for geometry: IslandGeometry) -> NSRect {
        geometry.screenFrame
    }

    func playChime() {
        guard IslandFlightSound.enabled else { return }
        chime?.stop()
        chime?.volume = 0.28
        chime?.play()
    }

    func hide() {
        light?.orderOut(nil)
        light = nil
    }
}

private struct MenuBarWave: View {
    @ObservedObject var service: IslandService
    @ObservedObject var store: AppStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let running = service.hasLitActivity
        let origin = service.geometry.screenFrame.width / 2 + service.geometry.offsetX + service.centerShift(in: store)
        let islandWidth = service.size(in: store).width
        let phase = service.phase(in: store)
        let shoulder: CGFloat = switch phase {
        case .open, .banner: IslandGeometry.flare
        case .preview: 9
        case .idle: 0
        default: 6
        }
        let barHeight = service.geometry.notch.height
        ZStack(alignment: .top) {
            if let arrival = service.waveArrival {
                TimelineView(.animation(paused: reduceMotion)) { timeline in
                    let elapsed = reduceMotion ? 1 : max(0, timeline.date.timeIntervalSince(arrival))
                    ZStack(alignment: .top) {
                        if !reduceMotion {
                            displayWave(origin: origin, barHeight: barHeight, elapsed: elapsed)
                        }
                        light(origin: origin, islandWidth: islandWidth, shoulder: shoulder,
                              elapsed: elapsed, running: running)
                            .frame(height: barHeight)
                    }
                }
            } else if running {
                light(origin: origin, islandWidth: islandWidth, shoulder: shoulder,
                      elapsed: IslandAlarmCue.lightDuration, running: true)
                    .frame(height: barHeight)
            }
            if let copiedAt = service.clipboardArrival {
                TimelineView(.animation(paused: reduceMotion)) { timeline in
                    let elapsed = reduceMotion ? 0.4 : max(0, timeline.date.timeIntervalSince(copiedAt))
                    clipboardGlow(origin: origin, islandWidth: islandWidth, barHeight: barHeight,
                                  shoulder: shoulder, wrapsBottom: phase != .open && phase != .banner,
                                  elapsed: elapsed)
                        .frame(height: barHeight + 26)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityHidden(true)
    }

    private func clipboardGlow(origin: CGFloat, islandWidth: CGFloat, barHeight: CGFloat,
                               shoulder: CGFloat, wrapsBottom: Bool, elapsed: TimeInterval) -> some View {
        Canvas { context, size in
            let strength = min(1, elapsed / 0.13) * min(1, max(0, (1.2 - elapsed) / 0.8))
            let bar = CGSize(width: size.width, height: barHeight)
            let contour = edgePath(in: bar, origin: origin, islandWidth: islandWidth,
                                   flare: shoulder, wrapsBottom: wrapsBottom)
            var glow = context
            glow.opacity = strength
            glow.addFilter(.blur(radius: 11))
            glow.stroke(contour, with: .color(Color(red: 0.12, green: 0.37, blue: 1)), lineWidth: 15)
            var core = context
            core.opacity = strength
            core.addFilter(.blur(radius: 3))
            core.stroke(contour, with: .color(.cyan), lineWidth: 5)
        }
    }

    private func displayWave(origin: CGFloat, barHeight: CGFloat, elapsed: TimeInterval) -> some View {
        Canvas { context, size in
            let center = CGPoint(x: origin, y: barHeight * 0.45)
            let farthestCorner = hypot(max(origin, size.width - origin), size.height - center.y)
            let width = farthestCorner * 0.38
            let progress = min(1, elapsed / 2.15)
            let crest = (farthestCorner + width) * (1 - pow(1 - progress, 1.5))
            let innerRadius = max(0, crest - width)
            let outerRadius = max(1, crest + width * 0.58)
            let attack = min(1, elapsed / 0.2)
            context.opacity = attack * (1 - 0.50 * progress)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
                Gradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: Color(red: 0.31, green: 0.40, blue: 0.94).opacity(0.10), location: 0.30),
                    .init(color: Color(red: 0.10, green: 0.65, blue: 0.90).opacity(0.23), location: 0.68),
                    .init(color: Color(red: 0.25, green: 0.95, blue: 0.77).opacity(0.17), location: 0.88),
                    .init(color: Color(red: 0.49, green: 0.96, blue: 0.88).opacity(0.30), location: 0.94),
                    .init(color: Color(red: 0.25, green: 0.95, blue: 0.77).opacity(0.12), location: 0.97),
                    .init(color: .clear, location: 1)
                ]),
                center: center, startRadius: innerRadius, endRadius: outerRadius))
        }
    }

    private func light(origin: CGFloat, islandWidth: CGFloat, shoulder: CGFloat,
                       elapsed: TimeInterval, running: Bool) -> some View {
        Canvas { context, size in
            let fadeIn = min(1, elapsed / 0.24)
            let fadeOut = min(1, max(0, (IslandAlarmCue.lightDuration - elapsed) / 0.95))
            let cyan = Color(red: 0.16, green: 0.78, blue: 1)
            let blue = Color(red: 0.30, green: 0.47, blue: 1)
            var illumination = context
            let waveOpacity = fadeIn * fadeOut
            illumination.opacity = max(running ? 0.36 : 0, waveOpacity)
            let contour = edgePath(in: size, origin: origin, islandWidth: islandWidth, flare: shoulder)
            var wash = illumination
            wash.addFilter(.blur(radius: 14))
            wash.stroke(contour, with: .color(blue.opacity(0.65)), lineWidth: 30)
            var halo = illumination
            halo.addFilter(.blur(radius: 4.5))
            halo.stroke(contour, with: .color(cyan.opacity(0.9)), lineWidth: 7)
            illumination.stroke(contour, with: .color(cyan.opacity(0.72)), lineWidth: 1.5)

            guard !reduceMotion else { return }
            // A broad swell travels outward along the illuminated edge.
            let reach = max(origin, size.width - origin)
            let progress = min(1, elapsed / 1.45)
            let distance = reach * (1 - pow(1 - progress, 1.4))
            let spread = reach * 0.48
            var swell = illumination
            swell.opacity = waveOpacity * (1 - 0.35 * progress)
            swell.addFilter(.blur(radius: 3))
            for direction in [-1.0, 1.0] {
                let center = origin + direction * distance
                swell.stroke(contour, with: .linearGradient(
                    Gradient(colors: [.clear, cyan.opacity(0.8), .white.opacity(0.9),
                                      cyan.opacity(0.8), .clear]),
                    startPoint: CGPoint(x: center - spread, y: 0),
                    endPoint: CGPoint(x: center + spread, y: 0)), lineWidth: 8)
            }
        }
    }

    private func edgePath(in size: CGSize, origin: CGFloat, islandWidth: CGFloat, flare: CGFloat, wrapsBottom: Bool = false) -> Path {
        let left = origin - islandWidth / 2 - 1
        let right = origin + islandWidth / 2 + 1
        let top: CGFloat = 1.5
        return Path { path in
            path.move(to: CGPoint(x: 0, y: top))
            path.addLine(to: CGPoint(x: left - flare, y: top))
            path.addQuadCurve(to: CGPoint(x: left, y: top + flare),
                              control: CGPoint(x: left, y: top))
            if wrapsBottom {
                let radius = min(8, islandWidth / 4)
                path.addLine(to: CGPoint(x: left, y: size.height - radius))
                path.addQuadCurve(to: CGPoint(x: left + radius, y: size.height),
                                  control: CGPoint(x: left, y: size.height))
                path.addLine(to: CGPoint(x: right - radius, y: size.height))
                path.addQuadCurve(to: CGPoint(x: right, y: size.height - radius),
                                  control: CGPoint(x: right, y: size.height))
            } else {
                path.addLine(to: CGPoint(x: left, y: size.height))
                path.move(to: CGPoint(x: right, y: size.height))
            }
            path.addLine(to: CGPoint(x: right, y: top + flare))
            path.addQuadCurve(to: CGPoint(x: right + flare, y: top),
                              control: CGPoint(x: right, y: top))
            path.addLine(to: CGPoint(x: size.width, y: top))
        }
    }
}
