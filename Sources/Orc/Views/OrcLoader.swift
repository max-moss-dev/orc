import SwiftUI

/// Orc's activity indicator: four dots at the corners of a diamond that swell and glow one after another, in a warm accent.
struct OrcLoader: View {
    var size: CGFloat = 16
    var tint = Color(red: 0.85, green: 0.52, blue: 0.38)

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(0..<4, id: \.self) { index in
                    let phase = (t / 1.3 - Double(index) / 4).truncatingRemainder(dividingBy: 1)
                    let pulse = max(0, sin(phase * .pi * 2)) // 0…1, each dot peaks a quarter turn after the last
                    Circle()
                        .fill(tint.opacity(0.35 + 0.65 * pulse))
                        .frame(width: size * (0.22 + 0.12 * pulse), height: size * (0.22 + 0.12 * pulse))
                        .offset(Self.offset(index, radius: size * 0.34))
                }
            }
            .frame(width: size, height: size)
        }
        .accessibilityLabel("Working")
    }

    private static func offset(_ index: Int, radius: CGFloat) -> CGSize {
        switch index {
        case 0: CGSize(width: 0, height: -radius)
        case 1: CGSize(width: radius, height: 0)
        case 2: CGSize(width: 0, height: radius)
        default: CGSize(width: -radius, height: 0)
        }
    }
}
