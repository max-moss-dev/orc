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

/// A quiet text or icon button: secondary until hovered, then a soft pill and full-strength text (red when destructive).
struct SubtleButtonStyle: ButtonStyle {
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        SubtleButtonBody(configuration: configuration, destructive: destructive)
    }

    private struct SubtleButtonBody: View {
        let configuration: ButtonStyle.Configuration
        let destructive: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            let active = enabled && (hovering || configuration.isPressed)
            configuration.label
                .foregroundStyle(active ? (destructive ? WorkspaceChrome.destructiveColor : Color.primary) : Color.secondary)
                .padding(.horizontal, 7).padding(.vertical, 4)
                .background(Color.primary.opacity(enabled ? (configuration.isPressed ? 0.12 : hovering ? 0.07 : 0) : 0),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .opacity(enabled ? 1 : 0.4)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

/// A quieter filled pill for actions that are not the main one on the page.
struct SecondaryButtonStyle: ButtonStyle {
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        SecondaryButtonBody(configuration: configuration, destructive: destructive)
    }

    private struct SecondaryButtonBody: View {
        let configuration: ButtonStyle.Configuration
        let destructive: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .lineLimit(1).fixedSize()
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(destructive ? WorkspaceChrome.destructiveColor : Color.primary)
                .padding(.horizontal, 11).frame(minHeight: 26)
                .background(Color.primary.opacity(configuration.isPressed ? 0.2 : hovering && enabled ? 0.15 : 0.08),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .opacity(enabled ? 1 : 0.45)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

/// The confirming step of a destructive action: a compact solid red pill.
struct DestructiveButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        DestructiveButtonBody(configuration: configuration)
    }

    private struct DestructiveButtonBody: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 11).frame(minHeight: 24)
                .background(WorkspaceChrome.destructiveColor.opacity(configuration.isPressed ? 0.7 : hovering ? 0.85 : 1),
                            in: RoundedRectangle(cornerRadius: 7))
                .contentShape(RoundedRectangle(cornerRadius: 7))
                .opacity(enabled ? 1 : 0.45)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

/// Orc's primary action: a solid pill in the text colour with inverted text, so it reads as the one main action in light and dark.
struct PrimaryButtonStyle: ButtonStyle {
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        PrimaryButtonBody(configuration: configuration, compact: compact)
    }

    private struct PrimaryButtonBody: View {
        let configuration: ButtonStyle.Configuration
        let compact: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.colorScheme) private var scheme
        @State private var hovering = false

        var body: some View {
            configuration.label
                .lineLimit(1).fixedSize()
                .font(.system(size: compact ? 12 : 13, weight: .semibold))
                .foregroundStyle(scheme == .dark ? Color.black : Color.white)
                .padding(.horizontal, compact ? 11 : 14)
                .frame(minHeight: compact ? 24 : 30)
                .background(Color.primary.opacity(configuration.isPressed ? 0.62 : hovering && enabled ? 1 : 0.8),
                            in: RoundedRectangle(cornerRadius: compact ? 7 : 9))
                .shadow(color: .black.opacity(hovering && enabled && !configuration.isPressed ? 0.28 : 0), radius: 6, y: 2)
                .scaleEffect(configuration.isPressed ? 0.97 : hovering && enabled ? 1.03 : 1)
                .contentShape(RoundedRectangle(cornerRadius: compact ? 7 : 9))
                .opacity(enabled ? 1 : 0.45)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

/// Right-click without a system menu: a transparent view that takes only right-button presses, so left clicks,
/// drags and hovers still reach the SwiftUI view below. The point is in window content coordinates, top-left origin.
private struct RightClickCatcher: NSViewRepresentable {
    let action: (CGPoint) -> Void

    final class CatcherView: NSView {
        var action: ((CGPoint) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? {
            NSApp.currentEvent?.type == .rightMouseDown ? super.hitTest(point) : nil
        }

        override func rightMouseDown(with event: NSEvent) {
            guard let content = window?.contentView else { return }
            let location = content.convert(event.locationInWindow, from: nil)
            action?(CGPoint(x: location.x, y: content.isFlipped ? location.y : content.bounds.height - location.y))
        }
    }

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.action = action
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) { view.action = action }
}

extension View {
    func onRightClick(_ action: @escaping (CGPoint) -> Void) -> some View {
        overlay(RightClickCatcher(action: action))
    }
}
