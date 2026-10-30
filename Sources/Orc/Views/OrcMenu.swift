import SwiftUI

// Orc's menu style. Every dropdown and right-click menu in Orc uses these pieces instead of SwiftUI `Menu`,
// `.contextMenu` or `.popover`, so menus look the same everywhere and never leave the window.
// See docs/ui-style.md for the rules (placement, sizes, colours, closing).

/// One row of Orc's own menus; they replace system menus so highlight and icons follow Orc's style.
struct OptionsItem: Identifiable {
    let id = UUID()
    let title: String
    let icon: String
    var destructive = false
    let action: () -> Void
}

struct ContextMenuRequest {
    /// Top-left of the menu in the window's content coordinates.
    let location: CGPoint
    let items: [OptionsItem]
}

struct OptionsMenuChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(6)
            .background(WorkspaceChrome.menuColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
    }
}

struct OptionsMenuSurface<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 2, content: content).modifier(OptionsMenuChrome())
    }
}

struct OptionsSectionTitle: View {
    let title: String
    var body: some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .lineLimit(1).padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 2)
    }
}

struct OptionsRowLabel: View {
    let title: String
    var icon: String?
    var destructive = false
    var checked = false
    /// Secondary text at the trailing edge: a shortcut number or the current value of a submenu.
    var trailing: String?
    var disclosure = false
    var body: some View {
        HStack(spacing: 10) {
            if let icon {
                Image(systemName: icon).font(.system(size: 13)).frame(width: 18)
                    .foregroundStyle(destructive ? WorkspaceChrome.destructiveColor : Color.secondary)
            }
            Text(title).font(.system(size: 13)).foregroundStyle(destructive ? WorkspaceChrome.destructiveColor : Color.primary)
            Spacer(minLength: 8)
            if checked {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary)
            } else if let trailing {
                Text(trailing).font(.system(size: 13)).foregroundStyle(.secondary)
            }
            if disclosure {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            }
        }
    }
}

struct OptionsRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { RowBody(configuration: configuration) }
    struct RowBody: View {
        let configuration: ButtonStyle.Configuration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .padding(.horizontal, 8).frame(height: 30)
                .background(Color.primary.opacity(configuration.isPressed ? 0.12 : hovering ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

struct OptionsRow: View {
    let title: String
    var icon: String?
    var destructive = false
    var checked = false
    var trailing: String?
    var disclosure = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            OptionsRowLabel(title: title, icon: icon, destructive: destructive, checked: checked, trailing: trailing, disclosure: disclosure)
        }
        .buttonStyle(OptionsRowStyle())
    }
}

/// A menu row with a trailing delete button that appears on hover, for lists the user can prune (chats).
struct OptionsDeletableRow: View {
    let title: String
    var icon: String?
    var checked = false
    var canDelete = true
    let action: () -> Void
    let delete: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 2) {
            OptionsRow(title: title, icon: icon, checked: checked && !hovering, action: action)
            if canDelete && hovering {
                Button(action: delete) {
                    Image(systemName: "trash").font(.system(size: 12)).foregroundStyle(WorkspaceChrome.destructiveColor)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Delete")
            }
        }
        .onHover { hovering = $0 }
    }
}
