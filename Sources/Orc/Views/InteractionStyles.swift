import SwiftUI

/// A consistent pointer target and visible feedback for compact window controls.
struct ChromeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ChromeButtonBody(configuration: configuration)
    }

    private struct ChromeButtonBody: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .frame(minWidth: 32, minHeight: 32)
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .background(Color.primary.opacity(enabled ? (configuration.isPressed ? 0.14 : hovering ? 0.08 : 0) : 0), in: RoundedRectangle(cornerRadius: 8))
                .opacity(enabled ? 1 : 0.4)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

struct ChromeHoverSurface: ViewModifier {
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content
            .background(Color.primary.opacity(hovering && enabled ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8))
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
