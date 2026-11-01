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
        // The hairline and the grab strip sit just outside the content, under it: a menu or popup that hangs out of the sidebar
        // (the chat's effort submenu) then draws over them instead of under a line.
        ZStack(alignment: .leading) {
            // A hairline in the text colour at 10%: visible on any app background without being a hard edge.
            Rectangle().fill(Color.primary.opacity(hovering || dragStart != nil ? 0.25 : 0.1)).frame(width: 1).offset(x: -1)
            // A wider invisible strip is the grab area.
            Color.clear.frame(width: 9).offset(x: -9).contentShape(Rectangle())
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
            content().frame(width: clamped)
        }
        .frame(width: clamped)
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

/// Lays children out in a row and starts a new line when the next one does not fit, like `flex-wrap: wrap`.
struct WrapLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = arrange(subviews, width: proposal.width ?? .infinity)
        let width = lines.map { $0.width }.max() ?? 0
        let height = lines.map { $0.height }.reduce(0, +) + lineSpacing * CGFloat(max(0, lines.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for item in line.items {
                subviews[item.index].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private struct Line {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Line] {
        var lines = [Line()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = lines[lines.count - 1].items.isEmpty ? size.width : lines[lines.count - 1].width + spacing + size.width
            if needed > width, !lines[lines.count - 1].items.isEmpty { lines.append(Line()) }
            var line = lines[lines.count - 1]
            line.width = line.items.isEmpty ? size.width : line.width + spacing + size.width
            line.height = max(line.height, size.height)
            line.items.append((index, size))
            lines[lines.count - 1] = line
        }
        return lines
    }
}
