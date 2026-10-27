import AppKit
import SwiftUI

/// A workspace tab. Several tabs may show the same app (Chat), so tabs have their own identity.
private struct PanelTab: Identifiable, Equatable {
    let id = UUID()
    let appID: UUID
    var pinned = false
}

private struct TabReorderDelegate: DropDelegate {
    let target: PanelTab
    @Binding var tabs: [PanelTab]
    @Binding var dragging: UUID?
    let onMoved: () -> Void

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target.id,
              let from = tabs.firstIndex(where: { $0.id == dragging }),
              let to = tabs.firstIndex(where: { $0.id == target.id }),
              tabs[from].pinned == tabs[to].pinned else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            tabs.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        onMoved()
        return true
    }
}

struct FloatingPanelView: View {
    @ObservedObject var store: AppStore
    /// Id of the selected tab, nil for the launcher.
    @State private var selectedID: UUID?
    @State private var openedTabs: [PanelTab] = []
    @State private var query = ""
    @State private var launcherOpen = true
    @State private var appChatOpenIDs: Set<UUID> = []
    @State private var versionsOpen = false
    @State private var draggingTab: UUID?
    @State private var restoredPinned = false
    @ObservedObject private var versionControl = AppVersionControl.shared
    @FocusState private var searchFocused: Bool

    private var selectedApp: MiniAppDefinition? {
        openedTabs.first { $0.id == selectedID }.flatMap { store.miniApp(with: $0.appID) }
    }
    private var isAppChatOpen: Bool { selectedID.map(appChatOpenIDs.contains) ?? false }

    private func toggleAppChat() {
        guard let id = selectedID else { return }
        if appChatOpenIDs.contains(id) { appChatOpenIDs.remove(id) } else { appChatOpenIDs.insert(id) }
    }
    private var filteredApps: [MiniAppDefinition] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.allMiniApps.filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
                || $0.details.localizedCaseInsensitiveContains(search)
        }
    }

    private var openedApps: [(tab: PanelTab, app: MiniAppDefinition)] {
        openedTabs.compactMap { tab in store.miniApp(with: tab.appID).map { (tab, $0) } }
    }

    private func title(of tab: PanelTab, app: MiniAppDefinition) -> String {
        let siblings = openedTabs.filter { $0.appID == tab.appID }
        guard siblings.count > 1, let n = siblings.firstIndex(of: tab) else { return app.name }
        return "\(app.name) \(n + 1)"
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().opacity(0.4)
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if let app = selectedApp, app.runtimeFolderPath != nil {
                            AppVersionBanner(app: app, showDetails: $versionsOpen).id(selectedID)
                        }
                        ZStack {
                            if selectedID == nil { launcher }
                            ForEach(openedApps, id: \.tab.id) { entry in
                                MiniAppContent(store: store, miniApp: entry.app, tabID: entry.tab.id)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .opacity(selectedID == entry.tab.id ? 1 : 0)
                                    .allowsHitTesting(selectedID == entry.tab.id)
                                    .accessibilityHidden(selectedID != entry.tab.id)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if isAppChatOpen, let app = selectedApp, let tabID = selectedID {
                        Divider()
                        ChatMiniAppView(chat: ChatStore.forMiniApp(app), miniApp: app) {
                            appChatOpenIDs.remove(tabID)
                        }
                        .id(tabID)
                        .frame(width: min(420, max(320, geometry.size.width * 0.38)))
                        .accessibilityIdentifier("miniapp-chat-" + app.id.uuidString)
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(minWidth: 720, minHeight: 500)
        .background(.regularMaterial)
        .onAppear {
            searchFocused = true
            restorePinned()
            versionControl.startMonitoring(apps: { store.allMiniApps }, reload: { store.reloadRuntimeMiniApps(announceInChat: false) })
        }
        .onChange(of: selectedID) { _, _ in
            if let app = selectedApp { Task { await versionControl.refresh(app) } }
        }
        .onChange(of: store.allMiniApps.map(\.id)) { _, ids in
            restorePinned()
            let before = openedTabs.count
            openedTabs.removeAll { !ids.contains($0.appID) }
            if openedTabs.count != before { savePinned() }
            appChatOpenIDs.formIntersection(openedTabs.map(\.id))
            if let selectedID, !openedTabs.contains(where: { $0.id == selectedID }) { showLauncher() }
        }
        .onChange(of: store.requestedMiniAppID) { _, id in
            if let app = store.miniApp(with: id) { open(app, forceNew: false) }
            store.requestedMiniAppID = nil
        }
        .background {
            Button("Find an App", action: showLauncher)
                .keyboardShortcut("k", modifiers: .command).hidden()
            Button("Next App", action: cycleApp)
                .keyboardShortcut(.tab, modifiers: .control).hidden()
            Button("Close Current App") {
                if let selectedID { close(selectedID) } else { closeLauncher() }
            }
            .keyboardShortcut("w", modifiers: [.command, .shift]).hidden()
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(openedApps, id: \.tab.id) { entry in
                            WorkspaceTab(title: title(of: entry.tab, app: entry.app), app: entry.app, selected: selectedID == entry.tab.id,
                                         pinned: entry.tab.pinned) {
                                selectedID = entry.tab.id
                                searchFocused = false
                            } close: {
                                close(entry.tab.id)
                            }
                            .onDrag {
                                draggingTab = entry.tab.id
                                return NSItemProvider(object: entry.tab.id.uuidString as NSString)
                            }
                            .onDrop(of: [.text], delegate: TabReorderDelegate(target: entry.tab, tabs: $openedTabs, dragging: $draggingTab, onMoved: savePinned))
                            .contextMenu {
                                Button(entry.tab.pinned ? "Unpin Tab" : "Pin Tab") { togglePin(entry.tab.id) }
                                if entry.app.kind == "chat" { Button("Duplicate Tab") { open(entry.app, forceNew: true) } }
                                Button("Delete App", role: .destructive) { store.deleteMiniApp(entry.app) }
                            }
                            .id(entry.tab.id)
                        }
                        if launcherOpen {
                            WorkspaceTab(title: "New tab", app: nil, selected: selectedID == nil,
                                         select: showLauncher, close: closeLauncher)
                                .id("launcher")
                        }
                        Button(action: showLauncher) {
                            Image(systemName: "plus").font(.system(size: 17, weight: .medium))
                                .frame(width: 38, height: 38)
                        }
                        .buttonStyle(ChromeButtonStyle())
                        .disabled(launcherOpen)
                        .help("New launcher tab · ⌘T")
                        .accessibilityLabel("New launcher tab")
                        .keyboardShortcut("t", modifiers: .command)
                        .id("new-tab-button")
                    }
                    .padding(.vertical, 3)
                }
                .onChange(of: selectedID) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                    else { proxy.scrollTo("new-tab-button", anchor: .trailing) }
                }
            }
            if let app = selectedApp, app.runtimeFolderPath != nil {
                let repo = versionControl.state(for: app)
                Button { versionsOpen.toggle() } label: {
                    GitHubMark()
                        .fill(repo.updateAvailable ? Color.blue : (repo.hasChanges ? Color.orange : Color.secondary))
                        .frame(width: 17, height: 17)
                        .frame(width: 32, height: 32)
                        .overlay(alignment: .topTrailing) {
                            if repo.hasChanges || repo.updateAvailable {
                                Circle().fill(repo.updateAvailable ? Color.blue : Color.orange).frame(width: 7, height: 7).offset(x: -4, y: 4)
                            }
                        }
                }
                .help("Versions and GitHub · \(repo.versionLabel)")
                .accessibilityLabel("Versions and GitHub")
                .popover(isPresented: $versionsOpen) { AppVersionControlView(app: app) }
            }
            Button { toggleAppChat() } label: {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 15))
                    .foregroundStyle(isAppChatOpen && selectedApp != nil ? Color.indigo : Color.secondary)
                    .frame(width: 32, height: 32)
            }
            .disabled(selectedApp == nil)
            .help(selectedApp.map { "Chat about \($0.name)" } ?? "Open an app to start its dedicated chat")
            .accessibilityLabel("Toggle app chat")
            Menu {
                SettingsLink { Text("Configuration…") }
                Divider()
                Button("Reload Apps") { store.reloadRuntimeMiniApps(announceInChat: false) }
                Button("Open Apps Folder") { store.openRuntimeMiniAppsFolder() }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Manage apps")
        }
        .buttonStyle(ChromeButtonStyle())
        .padding(.horizontal, 12).frame(height: 52)
    }

    private var launcher: some View {
        ScrollView {
            VStack(alignment: .center, spacing: 32) {
                VStack(spacing: 10) {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 24, weight: .light)).foregroundStyle(.indigo)
                        .frame(width: 58, height: 58)
                        .background(Color.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
                    Text("What would you like to open?")
                        .font(.system(size: 28, weight: .semibold, design: .rounded))
                    Text("A little space for everything you do.")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }.padding(.top, 26)
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Find an app…", text: $query)
                        .textFieldStyle(.plain).focused($searchFocused)
                        .onSubmit { if let app = filteredApps.first { open(app, forceNew: app.kind == "chat") } }
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain).help("Clear search")
                    }
                }
                .padding(16).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: 460)
                if filteredApps.isEmpty {
                    ContentUnavailableView(store.allMiniApps.isEmpty ? "No apps yet" : "No matching apps", systemImage: "square.grid.2x2", description: Text(store.allMiniApps.isEmpty ? "Open the apps folder to add an app." : "Try another name."))
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 20)], spacing: 16) {
                        ForEach(filteredApps) { app in
                            LauncherCard(app: app) { open(app, forceNew: app.kind == "chat") }
                                .contextMenu {
                                    Button("Open") { open(app, forceNew: false) }
                                    if app.kind == "chat" { Button("Open in New Tab") { open(app, forceNew: true) } }
                                    Divider()
                                    Button("Delete App", role: .destructive) { store.deleteMiniApp(app) }
                                }
                        }
                    }
                }
                if !store.runtimeMiniAppIssues.isEmpty {
                    Label("Some apps couldn’t load. Check Configuration for details.", systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.padding(32).frame(maxWidth: 960)
                .frame(maxWidth: .infinity)
        }
    }

    private func showLauncher() {
        launcherOpen = true
        query = ""
        selectedID = nil
        searchFocused = true
    }

    private func open(_ app: MiniAppDefinition, forceNew: Bool) {
        if forceNew || !openedTabs.contains(where: { $0.appID == app.id }) {
            let tab = PanelTab(appID: app.id)
            openedTabs.append(tab)
            selectedID = tab.id
        } else {
            selectedID = openedTabs.first { $0.appID == app.id }?.id
        }
        launcherOpen = false
        searchFocused = false
    }

    private func closeLauncher() {
        guard let last = openedTabs.last else { return }
        launcherOpen = false
        selectedID = last.id
        searchFocused = false
    }

    private static let pinnedKey = "OrcPinnedTabs"

    private func savePinned() {
        UserDefaults.standard.set(openedTabs.filter(\.pinned).map { $0.appID.uuidString }, forKey: Self.pinnedKey)
    }

    private func togglePin(_ id: UUID) {
        guard let index = openedTabs.firstIndex(where: { $0.id == id }) else { return }
        openedTabs[index].pinned.toggle()
        openedTabs = openedTabs.filter(\.pinned) + openedTabs.filter { !$0.pinned }
        savePinned()
    }

    /// Pinned tabs come back after a relaunch, once the apps have loaded.
    private func restorePinned() {
        guard !restoredPinned, !store.allMiniApps.isEmpty else { return }
        restoredPinned = true
        let ids = (UserDefaults.standard.stringArray(forKey: Self.pinnedKey) ?? []).compactMap(UUID.init)
        let restored = ids.filter { store.miniApp(with: $0) != nil }.map { PanelTab(appID: $0, pinned: true) }
        guard !restored.isEmpty else { return }
        openedTabs = restored + openedTabs
        if selectedID == nil { selectedID = restored.first?.id; launcherOpen = false }
    }

    private func close(_ id: UUID) {
        guard let index = openedTabs.firstIndex(where: { $0.id == id }), !openedTabs[index].pinned else { return }
        openedTabs.remove(at: index)
        appChatOpenIDs.remove(id)
        ChatStore.releaseTab(id)
        if selectedID == id {
            selectedID = openedTabs.isEmpty ? nil : openedTabs[min(index, openedTabs.count - 1)].id
        }
        if openedTabs.isEmpty { showLauncher() }
    }

    private func cycleApp() {
        let tabs: [UUID?] = openedTabs.map { Optional($0.id) } + (launcherOpen ? [nil] : [])
        guard !tabs.isEmpty else { showLauncher(); return }
        let index = tabs.firstIndex(of: selectedID).map { ($0 + 1) % tabs.count } ?? 0
        selectedID = tabs[index]
        searchFocused = selectedID == nil
    }

}

private struct WorkspaceTab: View {
    let title: String
    let app: MiniAppDefinition?
    let selected: Bool
    var pinned = false
    let select: () -> Void
    let close: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: select) {
                HStack(spacing: 8) {
                    if let app { AppGlyph(app: app, size: 24) }
                    else { Image(systemName: "square.grid.2x2").frame(width: 24) }
                    if !pinned { Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1) }
                }
                .padding(.leading, 10).padding(.trailing, pinned ? 10 : 6)
                .frame(height: 38)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(title).accessibilityLabel("Switch to \(title)")
            if !pinned { Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(hovering || selected ? .primary : .secondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close \(title)").accessibilityLabel("Close \(title)") }
        }
        .padding(2)
        .background(Color.primary.opacity(selected ? (hovering ? 0.105 : 0.09) : hovering ? 0.035 : 0), in: RoundedRectangle(cornerRadius: 11))
        .overlay(alignment: .bottom) {
            if selected { Capsule().fill(Color.indigo.opacity(0.8)).frame(width: 20, height: 2) }
        }
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct LauncherCard: View {
    let app: MiniAppDefinition
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 12) {
                AppGlyph(app: app, size: 58)
                Text(app.name).font(.system(size: 12, weight: .medium))
                    .lineLimit(2).multilineTextAlignment(.center)
                    .frame(height: 32, alignment: .top)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 18).padding(.horizontal, 10)
            .background(Color.primary.opacity(hovering ? 0.045 : 0), in: RoundedRectangle(cornerRadius: 18))
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .help(app.details)
        .accessibilityLabel("Open \(app.name)")
    }
}

private struct AppGlyph: View {
    let app: MiniAppDefinition
    let size: CGFloat
    private var tint: Color {
        switch app.kind {
        case "clipboardHistory": .orange
        case "activeApps": .blue
        case "musicPlayer": .pink
        case "imageMinifier": .purple
        case "socialDownloader": .teal
        case "devices": .green
        default: .indigo
        }
    }
    var body: some View {
        Image(systemName: app.icon.isEmpty ? "square.stack.3d.up" : app.icon)
            .font(.system(size: size * 0.43, weight: .medium))
            .foregroundStyle(tint).frame(width: size, height: size)
            .background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: size * 0.27))
    }
}

private struct MiniAppContent: View {
    @ObservedObject var store: AppStore
    var miniApp: MiniAppDefinition
    var tabID: UUID
    @State private var promptInput = ""
    var body: some View { appContent(miniApp) }
    @ViewBuilder
    private func appContent(_ miniApp: MiniAppDefinition) -> some View {
        if miniApp.runtimeWebManifest != nil {
            RuntimeWebAppHostView(store: store, miniApp: miniApp)
        } else if miniApp.runtimeManifest != nil {
            ScrollView {
                RuntimeMiniAppHostView(store: store, miniApp: miniApp)
                    .padding(12)
            }
        } else {
        switch miniApp.kind {
        case "chat":
            ChatMiniAppView(chat: ChatStore.forTab(tabID))
        case "clipboardHistory":
            ScrollView {
                ClipboardHistoryMiniApp(store: store)
                    .padding(12)
            }
        case "activeApps":
            ScrollView {
                ActiveAppsMiniApp(store: store)
                    .padding(12)
            }
        case "musicPlayer":
            ScrollView {
                MusicPlayerMiniApp(store: store)
                    .padding(12)
            }
        case "imageMinifier":
            ScrollView {
                ImageMinifierMiniApp(store: store)
                    .padding(12)
            }
        case "socialDownloader":
            ScrollView {
                SocialDownloaderMiniApp(store: store)
                    .padding(12)
            }
        case "devices":
            DevicesMiniAppView(store: store)
        default:
            PromptMiniAppFullView(store: store, miniApp: miniApp, input: $promptInput)
                .padding(12)
        }
        }
    }

}

private struct ActiveAppsMiniApp: View {
    @ObservedObject var store: AppStore
    @State private var searchText = ""
    @State private var expandedAppID: Int32?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    store.refreshActiveApps()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }

                Button {
                    store.resumeAllActiveApps()
                } label: {
                    Label("Resume All", systemImage: "play.circle")
                }

                Spacer()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Text("Sleep pauses the selected app and its child processes. Close asks the app to quit. Both affect the whole app, not one window.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                metricSummary("Apps", value: "\(filteredApps.count)", systemImage: "app")
                metricSummary("Memory", value: memoryLabel(forMegabytes: filteredApps.compactMap(\.residentMemoryMB).reduce(0, +)), systemImage: "memorychip")
                metricSummary("CPU", value: String(format: "%.1f%%", filteredApps.compactMap(\.cpuPercent).reduce(0, +)), systemImage: "speedometer")
            }

            if let status = store.activeAppsStatus, !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            TextField("Filter apps", text: $searchText)
                .textFieldStyle(.roundedBorder)

            if filteredApps.isEmpty {
                Text("No running apps found.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(filteredApps.prefix(20))) { app in
                        appRow(app, isExpanded: expandedAppID == app.id)
                    }
                }
            }
        }
        .onAppear {
            store.refreshActiveApps()
        }
    }

    private var filteredApps: [ActiveAppSnapshot] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.activeApps }
        return store.activeApps.filter { app in
            app.name.localizedCaseInsensitiveContains(query)
                || app.displaySubtitle.localizedCaseInsensitiveContains(query)
                || app.windowTitles.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private func appRow(_ app: ActiveAppSnapshot, isExpanded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                appIcon(for: app)
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(app.name)
                            .font(.headline)
                            .lineLimit(1)

                        if app.isActive {
                            Text("Active")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                        }

                        if app.isSuspended {
                            Text("Sleeping")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.18), in: Capsule())
                        }
                    }

                    Text(app.displaySubtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(memoryLabel(for: app))
                        .font(.caption)
                    Text(cpuLabel(for: app))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .monospacedDigit()

                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16)

                if app.isSuspended {
                    Button {
                        store.resumeActiveApp(app)
                    } label: {
                        Image(systemName: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .help("Resume app")
                } else {
                    Button {
                        store.sleepActiveApp(app)
                    } label: {
                        Image(systemName: "pause.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(app.processID == getpid())
                    .help("Sleep app and helper processes")
                }

                Button(role: .destructive) {
                    store.closeActiveApp(app)
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(app.processID == getpid())
                .help("Close app")
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.snappy(duration: 0.16)) {
                    expandedAppID = isExpanded ? nil : app.id
                }
            }

            if isExpanded, app.windowCount > 0 || !app.windowTitles.isEmpty {
                windowList(for: app)
            }

            if isExpanded {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], alignment: .leading, spacing: 6) {
                    detailPill("Uptime", value: app.elapsedTime ?? launchDateLabel(for: app), systemImage: "clock")
                    detailPill("User", value: app.userName ?? "--", systemImage: "person")
                    detailPill("Windows", value: "\(app.windowCount)", systemImage: "macwindow")
                    detailPill("Processes", value: "\(app.helperProcessCount + 1)", systemImage: "cpu")
                    detailPill("Virtual", value: memoryLabel(forMegabytes: app.virtualMemoryMB), systemImage: "internaldrive")
                    detailPill("RAM", value: memoryPercentLabel(for: app), systemImage: "chart.pie")
                    if let state = app.state, !state.isEmpty {
                        detailPill("State", value: state, systemImage: "waveform.path.ecg")
                    }
                    if let path = app.executableURL?.path ?? app.bundleURL?.path {
                        detailPill("Path", value: URL(fileURLWithPath: path).lastPathComponent, systemImage: "folder")
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(9)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
        }
    }

    private func windowList(for app: ActiveAppSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Open Windows", systemImage: "macwindow")
                .font(.caption.bold())
                .foregroundStyle(.secondary)

            if app.windows.isEmpty {
                Text("No visible window titles.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(app.windows.prefix(6)) { window in
                    HStack(spacing: 8) {
                        Text(window.title.isEmpty ? "Window" : window.title)
                            .font(.caption)
                            .lineLimit(1)

                        Spacer()

                        Button {
                            store.focusActiveAppWindow(app, windowTitle: window.title)
                        } label: {
                            Label("Go", systemImage: "arrow.up.forward.app")
                        }
                        .controlSize(.small)

                        Button(role: .destructive) {
                            store.closeActiveAppWindow(app, windowTitle: window.title)
                        } label: {
                            Label("Close", systemImage: "xmark")
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .buttonStyle(.bordered)
    }

    private func metricSummary(_ title: String, value: String, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: systemImage)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.bold())
                .monospacedDigit()
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailPill(_ title: String, value: String, systemImage: String) -> some View {
        Label {
            Text("\(title): \(value)")
                .lineLimit(1)
        } icon: {
            Image(systemName: systemImage)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(.thinMaterial, in: Capsule())
    }

    @ViewBuilder
    private func appIcon(for app: ActiveAppSnapshot) -> some View {
        if let bundleURL = app.bundleURL {
            Image(nsImage: NSWorkspace.shared.icon(forFile: bundleURL.path))
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "app.dashed")
                .font(.title2)
                .foregroundStyle(.secondary)
        }
    }

    private func memoryLabel(for app: ActiveAppSnapshot) -> String {
        memoryLabel(forMegabytes: app.residentMemoryMB)
    }

    private func memoryLabel(forMegabytes memory: Double?) -> String {
        guard let memory else { return "-- MB" }
        if memory >= 1024 {
            return String(format: "%.1f GB", memory / 1024)
        }
        return String(format: "%.0f MB", memory)
    }

    private func memoryPercentLabel(for app: ActiveAppSnapshot) -> String {
        guard let memoryPercent = app.memoryPercent else { return "--%" }
        return String(format: "%.1f%%", memoryPercent)
    }

    private func launchDateLabel(for app: ActiveAppSnapshot) -> String {
        guard let launchDate = app.launchDate else { return "--" }
        return launchDate.formatted(date: .omitted, time: .shortened)
    }

    private func cpuLabel(for app: ActiveAppSnapshot) -> String {
        guard let cpu = app.cpuPercent else { return "--% CPU" }
        return String(format: "%.1f%% CPU", cpu)
    }

    private func windowLabel(for app: ActiveAppSnapshot) -> String {
        let visibleTitles = app.windowTitles.prefix(3)
        if visibleTitles.isEmpty {
            return "\(app.windowCount) visible window\(app.windowCount == 1 ? "" : "s")"
        }
        return visibleTitles.joined(separator: " • ")
    }
}

private struct ImageMinifierMiniApp: View {
    @ObservedObject var store: AppStore
    @State private var quality = 0.72
    @State private var maxDimension = 1600.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pick images, resize the longest side, and export compressed JPEG copies.")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                Text("Quality: \(Int(quality * 100))%")
                    .font(.caption.bold())
                Slider(value: $quality, in: 0.2...0.9, step: 0.05)

                Text("Max side: \(Int(maxDimension)) px")
                    .font(.caption.bold())
                Slider(value: $maxDimension, in: 512...4096, step: 128)
            }

            HStack(spacing: 8) {
                Button {
                    store.minifyImages(quality: quality, maxDimension: Int(maxDimension))
                } label: {
                    Label("Choose Images", systemImage: "photo.badge.arrow.down")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    store.openImageMinifierOutputFolder()
                } label: {
                    Label("Open Folder", systemImage: "folder")
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.small)

            if let status = store.imageMinifierStatus, !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            } else {
                Label(store.imageMinifierOutputPath, systemImage: "folder")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        }
    }
}

private struct SocialDownloaderMiniApp: View {
    @ObservedObject var store: AppStore
    @State private var input = ""
    @State private var cookiesBrowser: YouTubeCookiesBrowser = .safari

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Paste a YouTube or Instagram URL. Uses yt-dlp and browser cookies when selected.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Cookies", selection: $cookiesBrowser) {
                ForEach(YouTubeCookiesBrowser.allCases) { browser in
                    Text(browser.displayName).tag(browser)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)

            TextField("YouTube or Instagram URL", text: $input)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    startDownload()
                }

            HStack(spacing: 8) {
                Button {
                    startDownload()
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .disabled(store.isVideoDownloading || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if store.isVideoDownloading {
                    Button {
                        store.cancelVideoDownload()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                }

                Spacer()

                Button {
                    store.openVideoDownloadsFolder()
                } label: {
                    Label("Open Folder", systemImage: "folder")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if let status = store.videoDownloadStatus, !status.isEmpty {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            Label(store.videoDownloadsPath, systemImage: "folder")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .textSelection(.enabled)
        }
    }

    private func startDownload() {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        input = ""
        store.downloadSocialVideo(value, cookiesBrowser: cookiesBrowser)
    }
}

private struct PromptMiniAppFullView: View {
    @ObservedObject var store: AppStore
    var miniApp: MiniAppDefinition
    @Binding var input: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !miniApp.details.isEmpty {
                Text(miniApp.details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            TextField("Input", text: $input, axis: .vertical)
                .lineLimit(4...10)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button {
                    let currentInput = input
                    input = ""
                    store.runMiniApp(miniApp, input: currentInput)
                } label: {
                    Label("Run", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.runningMiniAppIDs.contains(miniApp.id) || (needsInput && input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .safeAreaInset(edge: .bottom) {
            if let result = store.miniAppResults[miniApp.id] {
                ScrollView {
                    Text(result).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                }
                .frame(maxHeight: 260)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var needsInput: Bool {
        miniApp.promptTemplate.contains("{{input}}")
    }
}

private struct ClipboardHistoryMiniApp: View {
    @ObservedObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer()

                Button(role: .destructive) {
                    store.clearClipboardHistory()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.clipboardHistory.isEmpty)
                .help("Clear Clipboard History")
            }

            if store.clipboardHistory.isEmpty {
                Text("Copy text anywhere on your Mac and it will appear here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ForEach(store.clipboardHistory.prefix(5)) { item in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.text)
                                .font(.caption)
                                .lineLimit(2)
                                .textSelection(.enabled)
                            Text(item.copiedAt.formatted(date: .omitted, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            store.copyClipboardItem(item)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless)
                        .help("Copy")

                        Button(role: .destructive) {
                            store.removeClipboardItem(item)
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove")
                    }
                    .padding(6)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }
}

private struct MusicPlayerMiniApp: View {
    @ObservedObject var store: AppStore
    @State private var searchText = ""
    @State private var youtubeURL = ""
    @State private var cookiesBrowser: YouTubeCookiesBrowser = .safari
    @State private var selectedService: MusicServiceKind = .spotify

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            nowPlaying

            HStack(spacing: 8) {
                Button {
                    store.toggleMusicPlayback()
                } label: {
                    Label(store.isMusicPlaying ? "Pause" : "Play", systemImage: store.isMusicPlaying ? "pause.fill" : "play.fill")
                }

                Button {
                    store.stopMusic()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .disabled(store.currentMusicTrackID == nil)

                Spacer()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            serviceSearch
            youtubeDownload

            if store.musicTracks.isEmpty {
                Text("Search Spotify or Apple Music to add songs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 6) {
                    ForEach(store.musicTracks) { track in
                        HStack(spacing: 8) {
                            Image(systemName: trackIcon(for: track))
                                .foregroundStyle(.secondary)
                                .frame(width: 18)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.caption)
                                    .lineLimit(1)
                                Text(trackLocationLabel(for: track))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer()

                            Button {
                                store.playMusicTrack(track)
                            } label: {
                                Image(systemName: "play.fill")
                            }
                            .buttonStyle(.borderless)

                            Button(role: .destructive) {
                                store.removeMusicTrack(track)
                            } label: {
                                Image(systemName: "xmark")
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(7)
                        .background(Color.secondary.opacity(store.currentMusicTrackID == track.id ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
    }

    private var serviceSearch: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Service", selection: $selectedService) {
                ForEach([MusicServiceKind.spotify, .appleMusic]) { service in
                    Label(service.displayName, systemImage: service.systemImage)
                        .tag(service)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 8) {
                TextField("Search \(selectedService.displayName)", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        addSearch(openImmediately: true)
                    }

                Button {
                    addSearch(openImmediately: false)
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .disabled(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Button {
                    addSearch(openImmediately: true)
                } label: {
                    Label("Play", systemImage: "play.fill")
                }
                .disabled(searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private var youtubeDownload: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Cookies", selection: $cookiesBrowser) {
                ForEach(YouTubeCookiesBrowser.allCases) { browser in
                    Text(browser.displayName).tag(browser)
                }
            }
            .pickerStyle(.menu)
            .controlSize(.small)

            HStack(spacing: 8) {
                TextField("YouTube URL or search", text: $youtubeURL)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        downloadYouTube()
                    }

                Button {
                    downloadYouTube()
                } label: {
                    Label("Search & Download", systemImage: "arrow.down.circle")
                }
                .disabled(store.isMusicDownloading || youtubeURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if store.isMusicDownloading {
                    Button {
                        store.cancelMusicDownload()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            if let status = store.musicDownloadStatus, !status.isEmpty {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func downloadYouTube() {
        let url = youtubeURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        youtubeURL = ""
        store.downloadYouTubeAudio(url, cookiesBrowser: cookiesBrowser)
    }

    private func addSearch(openImmediately: Bool) {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        searchText = ""
        store.addMusicServiceSearch(query, service: selectedService, openImmediately: openImmediately)
    }

    private func trackLocationLabel(for track: MusicTrack) -> String {
        if !track.filePath.isEmpty {
            return URL(fileURLWithPath: track.filePath).deletingLastPathComponent().lastPathComponent
        }
        if let source = track.sourceURL, !source.isEmpty {
            return track.sourceKind ?? URL(string: source)?.host ?? "Source link"
        }
        return "Missing file or source"
    }

    private func trackIcon(for track: MusicTrack) -> String {
        if store.currentMusicTrackID == track.id && store.isMusicPlaying {
            return "speaker.wave.2.fill"
        }
        if let source = track.sourceURL, !source.isEmpty {
            return "link"
        }
        return "music.note"
    }

    private var nowPlaying: some View {
        let track = store.musicTracks.first(where: { $0.id == store.currentMusicTrackID })
        return HStack(spacing: 10) {
            Image(systemName: "music.note.list")
                .font(.title2)
                .frame(width: 34, height: 34)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 2) {
                Text(track?.title ?? "No song selected")
                    .font(.headline)
                    .lineLimit(1)
                Text(store.isMusicPlaying ? "Playing" : "Idle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
    }
}

