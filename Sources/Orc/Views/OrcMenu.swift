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
    /// The icon's colour and corner mark when it shows a state, as its toolbar button does (GitHub changes, a chat answering).
    var iconTint: Color?
    var iconMark: AnyView?
    var body: some View {
        HStack(spacing: 10) {
            if let icon {
                Group {
                    if icon == AppAction.gitHubIcon {
                        GitHubMark().fill(iconTint ?? Color.secondary).frame(width: 14, height: 14).frame(width: 18)
                    } else {
                        Image(systemName: icon).font(.system(size: 13)).frame(width: 18)
                            .foregroundStyle(destructive ? WorkspaceChrome.destructiveColor : iconTint ?? Color.secondary)
                    }
                }
                .overlay(alignment: .topTrailing) { iconMark?.offset(x: 5, y: -5) }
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
    var iconTint: Color?
    var iconMark: AnyView?
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            OptionsRowLabel(title: title, icon: icon, destructive: destructive, checked: checked, trailing: trailing, disclosure: disclosure,
                            iconTint: iconTint, iconMark: iconMark)
        }
        .buttonStyle(OptionsRowStyle())
    }
}

/// Where a submenu goes relative to its menu: beside it, or (when the menu has no room on either side) over its own rows.
enum SubmenuPlacement {
    case left, right, over

    /// The side with room for `width` (plus a 6 pt gap), left first; `over` when neither side has it.
    static func choose(roomLeft: CGFloat, roomRight: CGFloat, width: CGFloat) -> SubmenuPlacement {
        roomLeft >= width + 6 ? .left : roomRight >= width + 6 ? .right : .over
    }
}

/// A row that opens a submenu while the pointer is on the row or on the submenu (a short delay lets it cross the gap).
/// Menus that open upward (the chat's model menu) line the submenu's bottom edge up with the row, so it never runs below the window.
struct OptionsSubmenuRow<Content: View>: View {
    let title: String
    var trailing: String?
    var placement: SubmenuPlacement = .left
    var submenuWidth: CGFloat = 150
    @ViewBuilder var content: () -> Content
    @State private var overRow = false
    @State private var overSubmenu = false
    @State private var open = false

    private static var rowHeight: CGFloat { 30 }

    var body: some View {
        OptionsRow(title: title, trailing: trailing, disclosure: true) { open = true }
            .onHover { overRow = $0; update() }
            .overlay(alignment: placement == .right ? .bottomTrailing : placement == .left ? .bottomLeading : .bottomTrailing) {
                if open {
                    OptionsMenuSurface(content: content)
                        .frame(width: submenuWidth)
                        .onHover { overSubmenu = $0; update() }
                        .offset(offset)
                        .transition(.opacity)
                }
            }
    }

    /// The menu pads its rows by 6, so beside the menu means 6 more than the row's own edge, and its bottom padding lines up too.
    private var offset: CGSize {
        switch placement {
        case .left: CGSize(width: -(submenuWidth + 6), height: 6)
        case .right: CGSize(width: submenuWidth + 6, height: 6)
        case .over: CGSize(width: 0, height: -Self.rowHeight)
        }
    }

    /// Opens only once the pointer has rested on the row (so sweeping across the menu does not flash it) and closes shortly
    /// after the pointer leaves both. Whichever timer fires re-checks where the pointer is.
    private func update() {
        let hovering = overRow || overSubmenu
        guard hovering != open else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (hovering ? Self.openDelay : 0.18)) {
            if (overRow || overSubmenu) == hovering { open = hovering }
        }
    }

    static var openDelay: Double { 0.3 }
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

/// Every keyboard shortcut Orc offers, in one place: the panel below and the docs read from it.
enum OrcShortcuts {
    struct Item: Identifiable { let id = UUID(); let title: String; let keys: [String] }
    struct Group: Identifiable { let id = UUID(); let title: String; let items: [Item] }

    static let groups: [Group] = [
        Group(title: "Tabs", items: [
            Item(title: "New tab", keys: ["⌘", "T"]),
            Item(title: "Close tab", keys: ["⌘", "W"]),
            Item(title: "Next tab", keys: ["⌃", "⇥"]),
            Item(title: "Find an app", keys: ["⌘", "K"]),
            Item(title: "Reload the app", keys: ["⌘", "R"]),
        ]),
        Group(title: "Chat", items: [
            Item(title: "Send message", keys: ["⏎"]),
            Item(title: "New line or list item", keys: ["⇧", "⏎"]),
            Item(title: "Paste an image", keys: ["⌘", "V"]),
            Item(title: "Grab a screenshot", keys: ["⌘", "⇧", "S"]),
            Item(title: "Close the menu", keys: ["⎋"]),
        ]),
        Group(title: "Panels", items: [
            Item(title: "Terminal", keys: ["⌃", "`"]),
            Item(title: "Logs", keys: ["⌘", "⇧", "L"]),
        ]),
        Group(title: "Orc", items: [
            Item(title: "Show or hide Orc", keys: ["⌃", "⌥", "Space"]),
            Item(title: "Keyboard shortcuts", keys: ["⌘", "/"]),
        ]),
    ]
}

/// One tab of the shortcuts window: Orc's own keys, or the keys an app listed in its manifest.
struct ShortcutTab: Identifiable {
    let id: String
    let title: String
    let icon: String
    let groups: [OrcShortcuts.Group]
    /// Shown when the tab has no rows.
    var emptyHint: String?

    static let orcID = "orc"

    var count: Int { groups.reduce(0) { $0 + $1.items.count } }

    static func orc() -> ShortcutTab {
        ShortcutTab(id: orcID, title: "Orc", icon: "keyboard", groups: OrcShortcuts.groups)
    }

    /// An app's tab; nil when it lists none and is not `keepEmpty` (the app in front keeps its tab so the way to add shortcuts shows).
    static func app(_ app: MiniAppDefinition, keepEmpty: Bool) -> ShortcutTab? {
        let shortcuts = app.runtimeWebManifest?.shortcuts ?? []
        guard !shortcuts.isEmpty || keepEmpty else { return nil }
        var titles: [String] = []
        var items: [String: [OrcShortcuts.Item]] = [:]
        for shortcut in shortcuts {
            let group = shortcut.group ?? "Shortcuts"
            if items[group] == nil { titles.append(group) }
            items[group, default: []].append(OrcShortcuts.Item(title: shortcut.title, keys: shortcut.keys))
        }
        return ShortcutTab(id: app.id.uuidString, title: app.name, icon: app.icon.isEmpty ? "app.dashed" : app.icon,
                           groups: titles.map { OrcShortcuts.Group(title: $0, items: items[$0] ?? []) },
                           emptyHint: shortcuts.isEmpty ? "\(app.name) has not listed any shortcuts. Ask its chat to add them to the app's \u{201C}shortcuts\u{201D}." : nil)
    }

    /// Orc first, then the apps that list shortcuts (the app in front too, even with none).
    static func all(apps: [MiniAppDefinition], selected: MiniAppDefinition?) -> [ShortcutTab] {
        [orc()] + apps.compactMap { candidate in
            Self.app(candidate, keepEmpty: candidate.id == selected?.id && candidate.kind != "chat")
        }
    }

    /// The groups with a row matching `query` (title, or the keys as typed or spelled out), tagged with this tab's name.
    func matching(_ query: String) -> [OrcShortcuts.Group] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        return groups.compactMap { group in
            let items = group.items.filter { item in
                let text = (item.title + " " + item.keys.joined(separator: " ") + " " + group.title).lowercased()
                return words.allSatisfy { text.contains($0) }
            }
            return items.isEmpty ? nil : OrcShortcuts.Group(title: title + " · " + group.title, items: items)
        }
    }
}

/// The Keyboard Shortcuts window: a tab for Orc and one per app that lists shortcuts, with a search across all of them.
struct ShortcutsPanel: View {
    let tabs: [ShortcutTab]
    let size: CGSize
    let onClose: () -> Void
    @State private var selection: String
    @State private var query = ""
    @FocusState private var searching: Bool

    init(apps: [MiniAppDefinition], selected: MiniAppDefinition?, size: CGSize, onClose: @escaping () -> Void) {
        self.size = size
        let tabs = ShortcutTab.all(apps: apps, selected: selected)
        self.tabs = tabs
        self.onClose = onClose
        // The app in front opens on its own tab when it lists shortcuts; otherwise Orc's.
        let front = tabs.first { $0.id == selected?.id.uuidString && $0.count > 0 }
        _selection = State(initialValue: front?.id ?? ShortcutTab.orcID)
    }

    private var current: ShortcutTab { tabs.first { $0.id == selection } ?? tabs[0] }
    private var searchingAll: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                searchField
                Divider()
                ScrollView { rows.padding(.horizontal, 10).padding(.vertical, 8) }
            }
        }
        .frame(width: size.width, height: size.height)
        .background(Color(white: 0.085), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.4), radius: 24, y: 8)
        .onAppear { searching = true }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            OptionsSectionTitle(title: "Keyboard Shortcuts")
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(tabs) { tab in
                        Button { selection = tab.id; query = "" } label: {
                            HStack(spacing: 10) {
                                Image(systemName: tab.icon).font(.system(size: 13)).frame(width: 18).foregroundStyle(.secondary)
                                Text(tab.title).font(.system(size: 13)).lineLimit(1)
                                Spacer(minLength: 4)
                                if tab.count > 0 { Text("\(tab.count)").font(.system(size: 11)).foregroundStyle(.secondary) }
                            }
                            .padding(.horizontal, 8).frame(height: 30)
                            .background(Color.primary.opacity(tab.id == selection && !searchingAll ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(6)
        .frame(width: 190)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search shortcuts in all tabs", text: $query)
                .textFieldStyle(.plain).font(.system(size: 13)).focused($searching)
            if searchingAll {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Clear search")
            }
        }
        .padding(.horizontal, 14).frame(height: 40)
    }

    @ViewBuilder private var rows: some View {
        let groups = searchingAll ? tabs.flatMap { $0.matching(query) } : current.groups
        VStack(alignment: .leading, spacing: 2) {
            if groups.isEmpty {
                Text(searchingAll ? "No shortcut matches \u{201C}\(query)\u{201D}." : current.emptyHint ?? "No shortcuts.")
                    .font(.system(size: 13)).foregroundStyle(.secondary).padding(8)
            }
            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                if index > 0 { Divider().padding(.vertical, 6).padding(.horizontal, 8) }
                OptionsSectionTitle(title: group.title)
                ForEach(group.items) { item in
                    HStack {
                        Text(item.title).font(.system(size: 13))
                        Spacer(minLength: 12)
                        HStack(spacing: 3) {
                            ForEach(Array(item.keys.enumerated()), id: \.offset) { _, key in
                                Text(key).font(.system(size: 11, weight: .medium))
                                    .frame(minWidth: 18, minHeight: 18).padding(.horizontal, key.count > 1 ? 5 : 0)
                                    .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                            }
                        }
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).frame(height: 28)
                }
            }
        }
    }
}

/// What can be done with the selected app from the options menu. Any of them can be pinned to the toolbar.
enum AppAction: String, CaseIterable, Identifiable {
    case files, tools, versions, logs, terminal, inspect, chat, clone, folder

    var id: String { rawValue }

    /// Not an SF Symbol: the menu draws the GitHub mark, the same one the toolbar button uses.
    static let gitHubIcon = "github.mark"

    static let defaultPinned: Set<AppAction> = [.files, .versions, .chat]

    static func decode(_ raw: String) -> Set<AppAction> {
        Set(raw.split(separator: ",").compactMap { AppAction(rawValue: String($0)) })
    }

    static func encode(_ actions: Set<AppAction>) -> String {
        allCases.filter(actions.contains).map(\.rawValue).joined(separator: ",")
    }

    var title: String {
        switch self {
        case .files: return "Files"
        case .tools: return "Tools and Skills"
        case .versions: return "Versions and GitHub"
        case .logs: return "Logs"
        case .terminal: return "Terminal"
        case .inspect: return "Inspect Element"
        case .chat: return "Chat about this app"
        case .clone: return "Clone App"
        case .folder: return "Show App Folder"
        }
    }

    /// Keyboard shortcut shown beside the menu row, for the actions that have one.
    var shortcut: String? {
        switch self {
        case .terminal: return "⌃`"
        case .logs: return "⌘⇧L"
        default: return nil
        }
    }

    var menuTitle: String { self == .files ? "Edit Files" : title }

    var icon: String {
        switch self {
        case .files: return "folder"
        case .tools: return "wrench.and.screwdriver"
        case .versions: return Self.gitHubIcon
        case .logs: return "text.alignleft"
        case .terminal: return "terminal"
        case .inspect: return "viewfinder"
        case .chat: return "bubble.left.and.bubble.right"
        case .clone: return "plus.square.on.square"
        case .folder: return "folder.badge.gearshape"
        }
    }

    func help(for app: MiniAppDefinition) -> String {
        switch self {
        case .files: return "Files of \(app.name): open and edit them"
        case .chat: return "Chat about \(app.name)"
        case .logs: return "Logs of \(app.name)"
        case .terminal: return "Terminal in \(app.name)"
        default: return title
        }
    }

    /// Whether the action applies to the app (nil: no app is open, which only matters for the disabled chat button).
    func isAvailable(for app: MiniAppDefinition?) -> Bool {
        guard let app else { return self == .chat }
        if app.kind == "chat" { return false }
        switch self {
        case .files, .versions, .folder: return app.runtimeFolderPath != nil
        case .tools, .inspect: return app.runtimeWebManifest != nil
        case .logs, .terminal, .chat, .clone: return true
        }
    }
}

/// A menu row with a pin button that shows on hover (always when pinned): pinned actions get a button in the toolbar.
/// The pin and the row's shortcut share the far right edge, where every other row keeps its shortcut: the shortcut shows only
/// while there is no pin to show.
struct OptionsPinnableRow: View {
    let title: String
    var icon: String?
    var pinned: Bool
    var trailing: String?
    var iconTint: Color?
    var iconMark: AnyView?
    let action: () -> Void
    let togglePin: () -> Void
    @State private var hovering = false

    private var showsPin: Bool { hovering || pinned }

    var body: some View {
        OptionsRow(title: title, icon: icon, iconTint: iconTint, iconMark: iconMark, action: action)
            .overlay(alignment: .trailing) {
                if showsPin {
                    Button(action: togglePin) {
                        Image(systemName: pinned ? "pin.fill" : "pin")
                            .font(.system(size: 11))
                            .foregroundStyle(pinned ? Color.primary : Color.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 4)
                    .help(pinned ? "Unpin from the toolbar" : "Pin to the toolbar")
                    .accessibilityLabel(pinned ? "Unpin \(title)" : "Pin \(title)")
                } else if let trailing {
                    Text(trailing).font(.system(size: 13)).foregroundStyle(.secondary)
                        .padding(.trailing, 8).allowsHitTesting(false)
                }
            }
            .onHover { hovering = $0 }
    }
}
