import AppKit
import SwiftUI

/// What the large popup (Settings, ⌘,  and Keyboard Shortcuts, ⌘/) is showing.
enum PopupPage: Equatable {
    case settings(SettingsSection)
    case shortcuts
    case instructions
}

/// One popup for Orc's own pages: Settings, Keyboard Shortcuts (a sub-tab for Orc and one per app that lists shortcuts)
/// and what the chat agent is told.
struct OrcPopup: View {
    @ObservedObject var store: AppStore
    @Binding var page: PopupPage
    let tabs: [ShortcutTab]
    let size: CGSize
    let onClose: () -> Void
    @State private var shortcutTab: String
    @State private var query = ""
    @FocusState private var searching: Bool
    @State private var expanded: Set<String> = ["island", "shortcuts"]

    init(store: AppStore, page: Binding<PopupPage>, selected: MiniAppDefinition?, size: CGSize, onClose: @escaping () -> Void) {
        self.store = store
        _page = page
        let tabs = ShortcutTab.all(apps: store.allMiniApps, selected: selected)
        self.tabs = tabs
        self.size = size
        self.onClose = onClose
        // The app in front opens on its own sub-tab when it lists shortcuts; otherwise Orc's.
        let front = tabs.first { $0.id == selected?.id.uuidString && $0.count > 0 }
        _shortcutTab = State(initialValue: front?.id ?? ShortcutTab.orcID)
    }

    private var isSettings: Bool { if case .settings = page { true } else { false } }
    private var searchingAll: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    private var currentTab: ShortcutTab { tabs.first { $0.id == shortcutTab } ?? tabs[0] }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                switch page {
                case .settings(let section): SettingsView(store: store, embedded: true, section: section).id(section)
                case .shortcuts:
                    searchField
                    Divider()
                    ScrollView { shortcutRows.padding(.horizontal, 10).padding(.vertical, 8) }
                case .instructions: instructions
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .background(Color(white: 0.085), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.4), radius: 24, y: 8)
        .onChangeCompat(of: page) { page in if page == .shortcuts { searching = true } }
        .onAppear { if page == .shortcuts { searching = true } }
    }

    // MARK: Sidebar

    private func navRow(_ title: String, icon: String, selected: Bool, indent: CGFloat = 0, count: Int = 0, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 13)).frame(width: 18).foregroundStyle(.secondary)
                Text(title).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 { Text("\(count)").font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .padding(.leading, 8 + indent).padding(.trailing, 8).frame(height: 30)
            .background(Color.primary.opacity(selected ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            navRow("Settings", icon: "gearshape", selected: false) { if !isSettings { page = .settings(.chat) } }
            ForEach(SettingsSection.allCases) { section in
                navRow(section.title, icon: section.icon, selected: page == .settings(section), indent: 16) { page = .settings(section) }
            }
            navRow("Shortcuts", icon: "keyboard", selected: page == .shortcuts && !searchingAll) { page = .shortcuts; query = "" }
            ForEach(tabs) { tab in
                navRow(tab.title, icon: tab.icon, selected: page == .shortcuts && tab.id == shortcutTab && !searchingAll, indent: 16, count: tab.count) {
                    shortcutTab = tab.id; page = .shortcuts; query = ""
                }
            }
            navRow("Agent instructions", icon: "text.book.closed", selected: page == .instructions) { page = .instructions }
            Spacer(minLength: 0)
        }
        .padding(6)
        .frame(width: 200)
    }

    // MARK: Shortcuts

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search shortcuts in all apps", text: $query)
                .textFieldStyle(.plain).font(.system(size: 13)).focused($searching)
            if searchingAll {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Clear search")
            }
        }
        .padding(.horizontal, 14).frame(height: 40)
    }

    @ViewBuilder private var shortcutRows: some View {
        let groups = searchingAll ? tabs.flatMap { $0.matching(query) } : currentTab.groups
        VStack(alignment: .leading, spacing: 2) {
            if groups.isEmpty {
                Text(searchingAll ? "No shortcut matches \u{201C}\(query)\u{201D}." : currentTab.emptyHint ?? "No shortcuts.")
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

    // MARK: Agent instructions

    private var instructions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Agent instructions").font(.system(size: 22, weight: .semibold, design: .rounded))
                    Text("What the Chat agent reads when it builds or changes an app. Open a topic to read it or copy it.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                ForEach(AgentInstructions.topics(settings: store.settings)) { topic in
                    topicCard(topic)
                }
            }
            .padding(.horizontal, 28).padding(.vertical, 28)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func topicCard(_ topic: AgentInstructions.Topic) -> some View {
        let open = expanded.contains(topic.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    if open { expanded.remove(topic.id) } else { expanded.insert(topic.id) }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(open ? 90 : 0))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(topic.title).font(.system(size: 13, weight: .semibold))
                            Text(topic.summary).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(topic.text, forType: .string)
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            if open {
                ScrollView {
                    Text(topic.text).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 320).fixedSize(horizontal: false, vertical: true)
            }
        }
        .modifier(OrcCard())
    }
}
