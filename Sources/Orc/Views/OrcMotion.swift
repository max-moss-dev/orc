import SwiftUI

/// Orc's motion vocabulary, in the spirit of Apple's system springs. Everything that moves in Orc picks one of these
/// instead of a hand-tuned curve, so the whole app moves the same way.
/// - `smooth`: no overshoot. Swipes, content sliding into place, things that should feel steady.
/// - `snappy`: a fast spring that only just settles. Closing, dismissing, small state changes.
/// - `bouncy`: a visible, short overshoot. Something growing toward the user: an opening island, a popover, a sheet.
/// - `gentle`: a softer bounce for things that change size without being opened (the island's ears).
/// - `press`: very quick, for press feedback.
/// The springs are defined by response (seconds to settle, roughly) and damping (1 is no overshoot).
enum OrcMotion {
    static let smooth = Animation.spring(response: 0.38, dampingFraction: 1)
    static let snappy = Animation.spring(response: 0.3, dampingFraction: 0.86)
    static let bouncy = Animation.spring(response: 0.46, dampingFraction: 0.7)
    static let gentle = Animation.spring(response: 0.4, dampingFraction: 0.8)
    static let press = Animation.spring(response: 0.2, dampingFraction: 0.7)
    /// Tabs: the selected surface slides, new tabs grow in and closed ones shrink away.
    static let tab = Animation.spring(response: 0.34, dampingFraction: 0.88)
    /// Fades that should not bounce: content leaving, a hint appearing.
    static let fade = Animation.easeOut(duration: 0.18)

    /// Something appearing from where it comes from: a slight blur and scale that sharpen as it lands.
    static let arrive: AnyTransition = .modifier(
        active: Arrival(progress: 0), identity: Arrival(progress: 1)
    )

    struct Arrival: ViewModifier {
        var progress: CGFloat
        func body(content: Content) -> some View {
            content
                .opacity(progress)
                .scaleEffect(0.92 + 0.08 * progress)
                .blur(radius: (1 - progress) * 6)
        }
    }
}
