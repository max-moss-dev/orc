import AVFoundation
import Foundation

/// The soft "thwup" of a card landing in the notch (`IslandFlight`): a short rising suck of air, then a low, damped
/// thump as it sticks. Synthesised once, so there is no sound file to ship. Quiet, and silent when the user turned off
/// interface sound effects in System Settings → Sound.
@MainActor
enum IslandFlightSound {
    /// From the start of the sound to its thump: the caller plays it this much before the landing.
    static let lead: TimeInterval = 0.07

    private static let sampleRate = 44_100.0
    private static var engine: AVAudioEngine?
    private static var player: AVAudioPlayerNode?
    private static var stopTask: Task<Void, Never>?
    private static let buffer: AVAudioPCMBuffer? = makeBuffer()

    static var enabled: Bool {
        (UserDefaults.standard.object(forKey: "com.apple.sound.uiaudio.enabled") as? Bool) ?? true
    }

    static func play() {
        guard enabled, let buffer else { return }
        if engine == nil {
            let engine = AVAudioEngine(), player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: buffer.format)
            self.engine = engine
            self.player = player
        }
        guard let engine, let player else { return }
        do {
            if !engine.isRunning { try engine.start() }
        } catch {
            return
        }
        player.scheduleBuffer(buffer, at: nil, options: .interrupts)
        player.play()
        // The engine is let go after a while, so Orc does not hold the audio device open.
        stopTask?.cancel()
        stopTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            player.stop()
            engine.stop()
        }
    }

    private static func makeBuffer() -> AVAudioPCMBuffer? {
        let duration = 0.26
        let frames = AVAudioFrameCount(sampleRate * duration)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = frames
        var suckPhase = 0.0, thumpPhase = 0.0, bodyPhase = 0.0
        var noise: UInt32 = 0x9E3779B9
        var lowNoise = 0.0
        for i in 0..<Int(frames) {
            let t = Double(i) / sampleRate
            // 1. The suck: a breathy sine gliding up, swelling in and cut short right at the thump.
            var suck = 0.0
            if t < lead + 0.012 {
                let p = t / lead
                let freq = 320 + 900 * p * p
                suckPhase += 2 * .pi * freq / sampleRate
                let swell = min(1, p * 1.6) * (t > lead ? max(0, 1 - (t - lead) / 0.012) : 1)
                noise = noise &* 1_664_525 &+ 1_013_904_223
                let white = Double(Int32(bitPattern: noise)) / Double(Int32.max)
                lowNoise += (white - lowNoise) * 0.18
                suck = (sin(suckPhase) * 0.55 + lowNoise * 0.6) * swell * 0.22
            }
            // 2. The stick: a low thump dropping in pitch, with a rounder body under it, damped fast.
            var thump = 0.0
            if t >= lead {
                let d = t - lead
                let freq = 95 + 160 * exp(-d * 38)
                thumpPhase += 2 * .pi * freq / sampleRate
                bodyPhase += 2 * .pi * 210 / sampleRate
                let attack = min(1, d / 0.003)
                thump = (sin(thumpPhase) * exp(-d * 26) * 0.9 + sin(bodyPhase) * exp(-d * 45) * 0.25) * attack * 0.5
            }
            // A gentle fade at the very end, so there is no click.
            let tail = min(1, (duration - t) / 0.02)
            samples[i] = Float((suck + thump) * tail)
        }
        return buffer
    }
}
