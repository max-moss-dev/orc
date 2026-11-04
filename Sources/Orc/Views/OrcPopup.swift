import AppKit
import SwiftUI

/// What the large popup (Settings, ⌘,  and Keyboard Shortcuts, ⌘/) is showing.
enum PopupPage: Equatable {
    case settings(SettingsSection)
    case shortcuts
    case appSettings
    /// Tests: nil is the overview, otherwise an app id.
    case tests(String?)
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
    /// The app whose settings show (an app id), when the App settings page is open.
    @State private var settingsApp: String
    let settingApps: [MiniAppDefinition]
    /// Apps with files of their own, which Orc can test.
    let testApps: [MiniAppDefinition]
    @State private var query = ""
    @State private var escapeMonitor: Any?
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
        // Apps that declare settings, and the app in front even with none (so the way to add them shows).
        let withSettings = store.allMiniApps.filter { $0.runtimeWebManifest?.settings?.isEmpty == false || ($0.id == selected?.id && $0.runtimeWebManifest != nil) }
        settingApps = withSettings
        testApps = store.allMiniApps.filter { $0.runtimeFolderPath != nil }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        _settingsApp = State(initialValue: (withSettings.first { $0.id == selected?.id } ?? withSettings.first)?.id.uuidString ?? "")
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
                case .appSettings: appSettingsPage
                case .tests(let appID): testsPage(appID)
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
        .onAppear {
            if page == .shortcuts { searching = true }
            // Esc closes the popup wherever focus is (a text field, a toggle, the page behind it); with a search typed it
            // clears the search first.
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 53, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return event }
                if searchingAll { query = "" } else { onClose() }
                return nil
            }
        }
        .onDisappear {
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
            escapeMonitor = nil
        }
    }

    // MARK: Sidebar

    private func navRow(_ title: String, icon: String, selected: Bool, indent: CGFloat = 0, count: Int = 0,
                        expandable: Bool = false, expanded: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 13)).frame(width: 18).foregroundStyle(.secondary)
                Text(title).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 { Text("\(count)").font(.system(size: 11)).foregroundStyle(.secondary) }
                if expandable { Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary) }
            }
            .padding(.leading, 8 + indent).padding(.trailing, 8).frame(height: 30)
            .background(Color.primary.opacity(selected ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var isShortcuts: Bool { page == .shortcuts }
    private var isAppSettings: Bool { page == .appSettings }
    private var isTests: Bool { if case .tests = page { true } else { false } }

    /// One row per page group; only the open group lists its sub-pages, so the list fits however many apps there are.
    /// It scrolls when the open group is long.
    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                navRow("Settings", icon: "gearshape", selected: false, expandable: true, expanded: isSettings) { if !isSettings { page = .settings(.chat) } }
                if isSettings {
                    ForEach(SettingsSection.allCases) { section in
                        navRow(section.title, icon: section.icon, selected: page == .settings(section), indent: 16) { page = .settings(section) }
                    }
                }
                navRow("Shortcuts", icon: "keyboard", selected: isShortcuts && !searchingAll && tabs.count <= 1, expandable: tabs.count > 1, expanded: isShortcuts) {
                    page = .shortcuts; query = ""
                }
                if isShortcuts, tabs.count > 1 {
                    ForEach(tabs) { tab in
                        navRow(tab.title, icon: tab.icon, selected: tab.id == shortcutTab && !searchingAll, indent: 16, count: tab.count) {
                            shortcutTab = tab.id; page = .shortcuts; query = ""
                        }
                    }
                }
                navRow("App settings", icon: "slider.horizontal.3", selected: isAppSettings && settingApps.isEmpty,
                       expandable: !settingApps.isEmpty, expanded: isAppSettings) { page = .appSettings }
                if isAppSettings {
                    ForEach(settingApps) { app in
                        navRow(app.name, icon: app.icon.isEmpty ? "app.dashed" : app.icon, selected: app.id.uuidString == settingsApp,
                               indent: 16, count: app.runtimeWebManifest?.settings?.count ?? 0) {
                            settingsApp = app.id.uuidString; page = .appSettings
                        }
                    }
                }
                navRow("Tests", icon: "checkmark.seal", selected: page == .tests(nil), expandable: !testApps.isEmpty, expanded: isTests) { page = .tests(nil) }
                if isTests {
                    ForEach(testApps) { app in
                        navRow(app.name, icon: app.icon.isEmpty ? "app.dashed" : app.icon, selected: page == .tests(app.id.uuidString),
                               indent: 16, count: app.runtimeWebManifest?.tests?.count ?? 0) { page = .tests(app.id.uuidString) }
                    }
                }
                navRow("Agent instructions", icon: "text.book.closed", selected: page == .instructions) { page = .instructions }
            }
            .padding(6)
        }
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

    // MARK: App settings

    private var appSettingsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let app = settingApps.first(where: { $0.id.uuidString == settingsApp }) {
                    AppSettingsPage(store: store, app: app)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("App settings").font(.system(size: 22, weight: .semibold, design: .rounded))
                        Text("No app has settings yet. Ask an app's chat to add settings, and they appear here with a page for the app.")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 28).padding(.vertical, 28)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: Tests

    private func testsPage(_ appID: String?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let appID, let app = testApps.first(where: { $0.id.uuidString == appID }) {
                    AppTestsPage(app: app)
                } else {
                    TestsOverviewPage(store: store, apps: testApps) { page = .tests($0.id.uuidString) }
                }
            }
            .padding(.horizontal, 28).padding(.vertical, 28)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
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

/// One app's page of settings: the controls it declared, grouped, with the values Orc keeps.
private struct AppSettingsPage: View {
    @ObservedObject var store: AppStore
    let app: MiniAppDefinition

    private var specs: [AppSettingSpec] { app.runtimeWebManifest?.settings ?? [] }

    private var groups: [(title: String, specs: [AppSettingSpec])] {
        var titles: [String] = []
        var items: [String: [AppSettingSpec]] = [:]
        for spec in specs {
            let group = spec.group ?? "Settings"
            if items[group] == nil { titles.append(group) }
            items[group, default: []].append(spec)
        }
        return titles.map { ($0, items[$0] ?? []) }
    }

    var body: some View {
        let values = store.appSettingValues(app)
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text(app.name).font(.system(size: 22, weight: .semibold, design: .rounded))
                Text(specs.isEmpty
                     ? "\(app.name) has no settings. Ask its chat to add them to the app's \u{201C}settings\u{201D}."
                     : "Saved by Orc; \(app.name) reads them and reacts when they change.")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
            ForEach(groups, id: \.title) { group in
                VStack(alignment: .leading, spacing: 8) {
                    OrcSectionTitle(group.title).padding(.leading, 4)
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(group.specs.enumerated()), id: \.element.id) { index, spec in
                            if index > 0 { Divider().opacity(0.6) }
                            control(spec, value: values[spec.id] ?? spec.defaultValue)
                        }
                    }
                    .modifier(OrcCard())
                }
            }
        }
    }

    private func set(_ spec: AppSettingSpec, _ value: AppSettingValue) { store.setAppSetting(app, id: spec.id, value: value) }

    @ViewBuilder private func control(_ spec: AppSettingSpec, value: AppSettingValue) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            switch spec.type {
            case .toggle:
                Toggle(spec.title, isOn: Binding(get: { value == .bool(true) }, set: { set(spec, .bool($0)) })).toggleStyle(OrcCheckboxStyle())
            case .choice:
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(spec.title).font(.system(size: 13))
                    Spacer(minLength: 8)
                    WrapLayout {
                        ForEach(spec.options ?? []) { option in
                            if value == .string(option.value) {
                                Button(option.title) { set(spec, .string(option.value)) }.buttonStyle(PrimaryButtonStyle(compact: true))
                            } else {
                                Button(option.title) { set(spec, .string(option.value)) }.buttonStyle(SecondaryButtonStyle())
                            }
                        }
                    }
                }
            case .text:
                HStack(spacing: 10) {
                    Text(spec.title).font(.system(size: 13))
                    TextField("", text: Binding(
                        get: { if case .string(let text) = value { text } else { "" } },
                        set: { set(spec, .string($0)) }
                    ))
                    .textFieldStyle(.roundedBorder)
                }
            case .number:
                let number: Double = { if case .number(let n) = value { n } else { 0 } }()
                HStack(spacing: 10) {
                    Text(spec.title).font(.system(size: 13))
                    if let min = spec.min, let max = spec.max, max > min {
                        Slider(value: Binding(get: { number }, set: { set(spec, .number($0)) }), in: min...max, step: spec.step ?? 0.0001)
                        Text(Self.format(number)).font(.system(size: 13)).monospacedDigit().frame(width: 56, alignment: .trailing)
                    } else {
                        Spacer(minLength: 8)
                        TextField("", value: Binding(get: { number }, set: { set(spec, .number($0)) }), format: .number)
                            .textFieldStyle(.roundedBorder).frame(width: 90)
                    }
                }
            }
            if let note = spec.note {
                Text(note).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static func format(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.2f", value)
    }
}
