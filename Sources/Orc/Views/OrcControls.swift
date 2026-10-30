import AppKit
import SwiftUI

/// Orc's checkbox: a rounded square that fills with the text colour when on, instead of the system blue box.
struct OrcCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                OrcCheckmark(isOn: configuration.isOn)
                configuration.label.font(.system(size: 12)).foregroundStyle(.primary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

private struct OrcCheckmark: View {
    let isOn: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(isOn ? Color.primary.opacity(0.9) : Color.clear)
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(isOn ? 0 : 0.32), lineWidth: 1))
            .overlay {
                if isOn {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                        .foregroundStyle(scheme == .dark ? Color.black : Color.white)
                }
            }
            .frame(width: 16, height: 16)
            .animation(.easeOut(duration: 0.1), value: isOn)
    }
}

/// The panel on the right of an app (chat, versions). Its left edge can be dragged to change the width,
/// which is remembered and shared by whatever the sidebar shows.
struct ResizableSidebar<Content: View>: View {
    @Binding var width: Double
    /// The width of the area the sidebar lives in; it never takes more than 60% of it.
    let available: CGFloat
    @ViewBuilder var content: () -> Content
    @State private var dragStart: Double?
    @State private var hovering = false

    static var minWidth: Double { 300 }

    private var clamped: CGFloat { CGFloat(min(max(width, Self.minWidth), max(Self.minWidth, Double(available) * 0.6))) }

    var body: some View {
        content()
            .frame(width: clamped)
            // A hairline in the text colour at 10%: visible on any app background without being a hard edge.
            .overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(hovering || dragStart != nil ? 0.25 : 0.1)).frame(width: 1) }
            .overlay(alignment: .leading) {
                // A wider invisible strip is the grab area.
                Color.clear.frame(width: 9).offset(x: -4).contentShape(Rectangle())
                    .onHover { inside in
                        hovering = inside
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            let start = dragStart ?? Double(clamped)
                            dragStart = start
                            width = min(max(start - Double(value.translation.width), Self.minWidth), max(Self.minWidth, Double(available) * 0.6))
                        }
                        .onEnded { _ in dragStart = nil })
            }
            .onDisappear { if hovering { NSCursor.pop(); hovering = false } }
    }
}

/// One group of a page: a softly lit card with a hairline edge (versions sidebar, settings).
struct OrcCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}

/// A text field that sits inside a card, a step darker than the card itself.
struct OrcInsetField: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain).font(.system(size: 13))
            .padding(11)
            .background(scheme == .dark ? Color.black.opacity(0.28) : Color.black.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

struct OrcSectionTitle: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View { Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary) }
}
