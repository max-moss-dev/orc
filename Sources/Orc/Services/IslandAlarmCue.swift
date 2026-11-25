import AppKit
import SwiftUI

/// A click-through window keeps menu bar lighting independent of island hit testing.
@MainActor
final class IslandAlarmCue {
    nonisolated fileprivate static let lightDuration: TimeInterval = 3.2

    private var light: NSPanel?
    private var wave: NSPanel?
    private let chime = NSSound(contentsOfFile: "/System/Library/Sounds/Glass.aiff", byReference: true)

    func install(service: IslandService) {
        let frame = service.geometry.screenFrame
        light = makePanel(frame: frame, level: NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1),
                          content: MenuBarWave(service: service))
        let waveLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        wave = makePanel(frame: frame, level: waveLevel, content: DisplayWaveOverlay(service: service))
        refresh(service: service)
    }

    private func makePanel<Content: View>(frame: NSRect, level: NSWindow.Level, content: Content) -> NSPanel {
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = level
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenNone, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        let host = NSHostingView(rootView: content.frame(maxWidth: .infinity, maxHeight: .infinity))
        host.sizingOptions = []
        panel.contentView = host
        panel.setFrame(frame, display: true)
        return panel
    }

    func refresh(service: IslandService) {
        guard let light, let wave else { return }
        let frame = service.geometry.screenFrame
        let visible = !displayHasFullScreenWindow(frame)
        for panel in [light, wave] {
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            if !visible {
                if panel.isVisible { panel.orderOut(nil) }
            } else if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        }
    }

    private func displayHasFullScreenWindow(_ frame: NSRect) -> Bool {
        guard let primary = NSScreen.screens.first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        // Window Server bounds use the upper-left corner of the primary display as their origin.
        let display = CGRect(x: frame.minX - primary.frame.minX, y: primary.frame.maxY - frame.maxY,
                             width: frame.width, height: frame.height)
        return windows.contains { window in
            guard window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return abs(rect.minX - display.minX) <= 2 && abs(rect.minY - display.minY) <= 2
                && abs(rect.width - display.width) <= 2 && abs(rect.height - display.height) <= 2
        }
    }

    func playChime() {
        guard IslandFlightSound.enabled else { return }
        guard let chime else { NSSound.beep(); return }
        if chime.isPlaying { chime.stop() }
        chime.volume = 0.42
        if !chime.play() { NSSound.beep() }
    }

    func hide() {
        light?.orderOut(nil)
        light = nil
        wave?.orderOut(nil)
        wave = nil
    }
}

private struct MenuBarWave: View {
    @ObservedObject var service: IslandService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let running = service.hasLitActivity
        let origin = service.geometry.screenFrame.width / 2 + service.geometry.offsetX
        let barHeight = service.geometry.notch.height
        let tint = Color(islandHex: service.waveStatus.tint) ?? .white
        ZStack(alignment: .top) {
            if let arrival = service.waveArrival {
                TimelineView(.animation(paused: reduceMotion)) { timeline in
                    let elapsed = reduceMotion ? 1 : max(0, timeline.date.timeIntervalSince(arrival))
                    light(origin: origin, elapsed: elapsed, running: running, tint: tint)
                        .frame(height: 24)
                        .clipped()
                        .padding(.top, barHeight)
                }
            } else if running {
                light(origin: origin, elapsed: IslandAlarmCue.lightDuration, running: true, tint: .white)
                    .frame(height: 24)
                    .clipped()
                    .padding(.top, barHeight)
            }
            if let copiedAt = service.clipboardArrival {
                TimelineView(.animation(paused: reduceMotion)) { timeline in
                    let elapsed = reduceMotion ? 0.4 : max(0, timeline.date.timeIntervalSince(copiedAt))
                    clipboardGlow(origin: origin, elapsed: elapsed)
                        .frame(height: 24)
                        .clipped()
                        .padding(.top, barHeight)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityHidden(true)
    }

    private func clipboardGlow(origin: CGFloat, elapsed: TimeInterval) -> some View {
        Canvas { context, size in
            let strength = min(1, elapsed / 0.13) * min(1, max(0, (1.2 - elapsed) / 0.8))
            var glow = context
            glow.opacity = strength
            glow.addFilter(.blur(radius: 5))
            let y: CGFloat = 2
            let spread = size.width * 0.46
            glow.stroke(edgePath(in: size), with: .linearGradient(
                Gradient(colors: [.clear, .white.opacity(0.78), .clear]),
                startPoint: CGPoint(x: origin - spread, y: y),
                endPoint: CGPoint(x: origin + spread, y: y)), lineWidth: 7)
        }
    }

    private func light(origin: CGFloat, elapsed: TimeInterval, running: Bool, tint: Color) -> some View {
        Canvas { context, size in
            let fadeIn = min(1, elapsed / 0.24)
            let fadeOut = min(1, max(0, (IslandAlarmCue.lightDuration - elapsed) / 0.95))
            var illumination = context
            let waveOpacity = fadeIn * fadeOut
            illumination.opacity = max(running ? 0.36 : 0, waveOpacity)
            let contour = edgePath(in: size)
            var wash = illumination
            wash.addFilter(.blur(radius: 14))
            wash.stroke(contour, with: .color(tint.opacity(0.35)), lineWidth: 30)
            var halo = illumination
            halo.addFilter(.blur(radius: 4.5))
            halo.stroke(contour, with: .color(tint.opacity(0.75)), lineWidth: 7)
            illumination.stroke(contour, with: .color(tint.opacity(0.55)), lineWidth: 1.5)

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
                    Gradient(colors: [.clear, tint.opacity(0.55), tint.opacity(0.9),
                                      tint.opacity(0.55), .clear]),
                    startPoint: CGPoint(x: center - spread, y: 0),
                    endPoint: CGPoint(x: center + spread, y: 0)), lineWidth: 8)
            }
        }
    }

    private func edgePath(in size: CGSize) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 0, y: 2))
            path.addLine(to: CGPoint(x: size.width, y: 2))
        }
    }
}


private struct DisplayWaveOverlay: View {
    @ObservedObject var service: IslandService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            if !reduceMotion, let arrival = service.waveArrival {
                let origin = service.geometry.screenFrame.width / 2 + service.geometry.offsetX
                let tint = Color(islandHex: service.waveStatus.tint) ?? .white
                let protectedTop = service.geometry.notch.height + 64
                TimelineView(.animation) { timeline in
                    let elapsed = max(0, timeline.date.timeIntervalSince(arrival))
                    displayWave(origin: origin, elapsed: elapsed, tint: tint, protectedTop: protectedTop,
                                seed: arrival.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 100))
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func displayWave(origin: CGFloat, elapsed: TimeInterval, tint: Color, protectedTop: CGFloat,
                             seed: Double) -> some View {
        Canvas { context, size in
            let duration = 1.25
            let progress = min(1, elapsed / duration)
            let intensity = min(1, elapsed / 0.10) * min(1, max(0, (duration - elapsed) / 0.28))
            let screen = Path(CGRect(origin: .zero, size: size))
            context.clip(to: Path(CGRect(x: 0, y: protectedTop, width: size.width,
                                         height: max(0, size.height - protectedTop))))

            context.drawLayer { layer in
                let fronts = (0..<2).map {
                    wavefront(in: size, origin: origin, progress: progress, elapsed: elapsed, seed: seed, index: $0)
                }
                var glow = layer
                glow.addFilter(.blur(radius: 19))
                for (index, front) in fronts.enumerated() {
                    glow.stroke(front, with: .color(tint.opacity(index == 0 ? 0.105 : 0.058)),
                                lineWidth: index == 0 ? 49 : 33)
                }
                var crest = layer
                crest.addFilter(.blur(radius: 5))
                for (index, front) in fronts.enumerated() {
                    let colors: [Color] = [.clear, tint.opacity(0.20), tint.opacity(0.06),
                                           tint.opacity(0.25), tint.opacity(0.09), tint.opacity(0.19), .clear]
                    let drift = sin(seed + elapsed * 1.3 + Double(index)) * size.width * 0.13
                    crest.stroke(front, with: .linearGradient(
                        Gradient(colors: colors),
                        startPoint: CGPoint(x: drift - size.width * 0.24, y: 0),
                        endPoint: CGPoint(x: drift + size.width * 1.24, y: 0)),
                        lineWidth: index == 0 ? 3 : 2)
                }

                for index in 0..<23 {
                    let phase = seed + Double(index) * 2.39996
                    let fraction = (Double(index) + 0.5 + 0.42 * sin(phase)) / 23
                    let drift = sin(phase * 1.9) * elapsed * 15
                    let x = size.width * fraction + drift
                    let y = waveHeight(at: fraction, in: size, origin: origin, progress: progress,
                                       elapsed: elapsed, seed: seed, band: 0) - 17 - 35 * abs(cos(phase))
                    let radius = 0.65 + 0.75 * abs(sin(phase))
                    let opacity = 0.10 + 0.25 * pow(max(0, sin(phase + elapsed * 3)), 2)
                    layer.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius,
                                                       width: radius * 2, height: radius * 2)),
                               with: .color(tint.opacity(opacity)))
                }

                layer.blendMode = .destinationIn
                let fadeEnd = min(1, 50 / max(1, size.height - protectedTop))
                layer.fill(screen, with: .linearGradient(
                    Gradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black.opacity(intensity), location: fadeEnd),
                        .init(color: .black.opacity(intensity), location: 1)
                    ]),
                    startPoint: CGPoint(x: 0, y: protectedTop),
                    endPoint: CGPoint(x: 0, y: size.height)))
            }
        }
    }

    private func wavefront(in size: CGSize, origin: CGFloat, progress: Double, elapsed: TimeInterval,
                           seed: Double, index: Int) -> Path {
        Path { path in
            for step in 0...96 {
                let fraction = Double(step) / 96
                let y = waveHeight(at: fraction, in: size, origin: origin, progress: progress,
                                   elapsed: elapsed, seed: seed, band: Double(index))
                let point = CGPoint(x: size.width * fraction, y: y)
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
    }

    private func waveHeight(at fraction: Double, in size: CGSize, origin: CGFloat, progress: Double,
                            elapsed: TimeInterval, seed: Double, band: Double) -> CGFloat {
        let travel = size.height * 1.42 * (1 - pow(1 - progress, 1.35))
        let spread = max(1, max(origin, size.width - origin))
        let lateral = (size.width * fraction - origin) / spread
        let amplitude = min(size.height * 0.033, 35) * min(1, progress * 4)
        let phase = seed * 0.79 + band * 0.68
        let sweep = size.height * 0.12 * pow(abs(lateral), 1.5)
        let drift = sin(phase * 0.6) * lateral * size.height * 0.045
        let movement = sin(fraction * 8.9 + phase + elapsed * 1.8)
            + 0.40 * sin(fraction * 18 + phase * 1.8 - elapsed * 1.3)
            + 0.18 * sin(fraction * 31 + phase * 0.4 + elapsed * 1.1)
        return travel - sweep + drift + amplitude * movement - band * (27 + 22 * progress)
    }
}
