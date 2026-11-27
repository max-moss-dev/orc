import AppKit
import SwiftUI

/// A workspace tab. Several tabs may show the same app (Chat), so tabs have their own identity.
private struct PanelTab: Identifiable, Equatable {
    let id = UUID()
    let appID: UUID
    var pinned = false
}

/// A tab that belongs to an app: one file's unsaved changes (from the versions sidebar) or the app's file editor.
private struct AuxTab: Identifiable, Equatable {
    enum Kind { case diff, editor }
    let id = UUID()
    let kind: Kind
    let appID: UUID
    var path = ""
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
    /// The selected tab's surface slides between tabs instead of jumping.
    @Namespace private var tabSelection
    @State private var openedTabs: [PanelTab] = []
    @State private var auxTabs: [AuxTab] = []
    @State private var query = ""
    @State private var launcherOpen = true
    @State private var appChatOpenIDs: Set<UUID> = []
    /// Tabs whose versions sidebar is open. Like the chat, it belongs to one tab, not to the window.
    @State private var versionsOpenIDs: Set<UUID> = []
    @AppStorage("OrcSidebarWidth") private var sidebarWidth = 400.0
    @State private var isFullScreen = false
    @State private var menuOpen = false
    /// Settings, Keyboard Shortcuts and the agent instructions share one popup.
    @State private var popupPage: PopupPage?
    /// When ⌘W last closed a tab.
    @State private var lastTabClose = Date.distantPast
    @State private var capabilitiesOpen = false
    @State private var dockOpen = false
    @AppStorage("OrcDockTab") private var dockTab = DockTab.logs
    @AppStorage("OrcDockHeight") private var dockHeight = 260.0
    /// App actions shown as buttons in the toolbar, set by pinning them in the options menu.
    @AppStorage("OrcPinnedAppActions") private var pinnedRaw = AppAction.encode(AppAction.defaultPinned)
    @State private var contextMenu: ContextMenuRequest?
    @State private var draggingTab: UUID?
    @State private var restoredWorkspace = false
    @ObservedObject private var versionControl = AppVersionControl.shared
    @ObservedObject private var notices = AppNotices.shared
    @ObservedObject private var chatActivity = AppChatStatus.shared
    @ObservedObject private var backgrounds = WebBackgroundTracker.shared
    @ObservedObject private var groupStore = AppGroupStore.shared
    @State private var searchFocused = true
    @State private var launcherMode = LauncherMode.find
    @State private var launcherDraft = LauncherDraft()
    @State private var launcherDrag: LauncherDrag?
    @State private var launcherDropTarget: String?
    /// Index into `filteredApps` of the card Tab has moved to; Return opens it.
    @State private var highlighted = 0

    /// The app of the selected tab; a diff tab belongs to its app, so the versions sidebar and chat stay available there.
    private var selectedApp: MiniAppDefinition? {
        if let diff = auxTabs.first(where: { $0.id == selectedID }) { return store.miniApp(with: diff.appID) }
        return openedTabs.first { $0.id == selectedID }.flatMap { store.miniApp(with: $0.appID) }
    }
    /// The app whose editor tab is selected, for the toolbar's Files button.
    private var selectedEditorApp: MiniAppDefinition? {
        guard let tab = auxTabs.first(where: { $0.id == selectedID && $0.kind == .editor }) else { return nil }
        return store.miniApp(with: tab.appID)
    }

    private var versionsOpen: Bool {
        get { selectedID.map(versionsOpenIDs.contains) ?? false }
        nonmutating set {
            guard let id = selectedID else { return }
            if newValue { versionsOpenIDs.insert(id) } else { versionsOpenIDs.remove(id) }
        }
    }
    private var versionsBinding: Binding<Bool> { Binding(get: { versionsOpen }, set: { versionsOpen = $0 }) }
    private var isAppChatOpen: Bool { selectedID.map(appChatOpenIDs.contains) ?? false }

    private func toggleAppChat() {
        guard let id = selectedID else { return }
        if appChatOpenIDs.contains(id) && !versionsOpen { appChatOpenIDs.remove(id) }
        else { versionsOpen = false; appChatOpenIDs.insert(id) }
    }
    /// The launcher's sections in display order: pinned core apps, each group, then the apps in no group.
    private var launcherSections: [LauncherSection] {
        LauncherLayout.sections(apps: store.allMiniApps, groups: groupStore.groups, membership: groupStore.membership, order: groupStore.order, search: query)
    }
    private var filteredApps: [MiniAppDefinition] { launcherSections.flatMap(\.apps) }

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
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        if let app = selectedApp, app.runtimeFolderPath != nil {
                            AppVersionBanner(app: app, showDetails: versionsBinding,
                                             fill: backgrounds.color(for: app.id) ?? WorkspaceChrome.contentColor).id(selectedID)
                        }
                        ZStack {
                            if selectedID == nil { launcher }
                            ForEach(auxTabs.filter { $0.kind == .diff && $0.id == selectedID }) { tab in
                                if let diffApp = store.miniApp(with: tab.appID) {
                                    FileDiffView(app: diffApp, path: tab.path, onEdit: { openEditor(diffApp, path: tab.path) })
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                        .id(tab.id)
                                }
                            }
                            // Editors stay alive behind the other tabs, so unsaved edits and undo history survive switching.
                            ForEach(auxTabs.filter { $0.kind == .editor }) { tab in
                                if let editorApp = store.miniApp(with: tab.appID), let folder = editorApp.runtimeFolderPath {
                                    FileEditorView(model: FileEditorModel.model(for: tab.id, folder: URL(fileURLWithPath: folder, isDirectory: true)),
                                                   app: editorApp, selected: selectedID == tab.id)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                        .opacity(selectedID == tab.id ? 1 : 0)
                                        .allowsHitTesting(selectedID == tab.id)
                                        .accessibilityHidden(selectedID != tab.id)
                                }
                            }
                            ForEach(openedApps, id: \.tab.id) { entry in
                                MiniAppContent(store: store, miniApp: entry.app, tabID: entry.tab.id, isActive: selectedID == entry.tab.id)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .opacity(selectedID == entry.tab.id ? 1 : 0)
                                    .allowsHitTesting(selectedID == entry.tab.id)
                                    .accessibilityHidden(selectedID != entry.tab.id)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if dockOpen {
                            BottomDock(tab: $dockTab, height: $dockHeight, maxHeight: geometry.size.height - 160,
                                       appKey: selectedApp?.logKey, folder: selectedApp?.runtimeFolderPath) { dockOpen = false }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if let app = selectedApp, let tabID = selectedID {
                        if versionsOpen, app.runtimeFolderPath != nil {
                            ResizableSidebar(width: $sidebarWidth, available: geometry.size.width) {
                                AppVersionControlView(app: app, onClose: { versionsOpen = false }, onOpenDiff: { openDiff(app, $0) })
                            }
                            .id("versions-" + tabID.uuidString)
                        } else if isAppChatOpen, app.kind != "chat" {
                            ResizableSidebar(width: $sidebarWidth, available: geometry.size.width) {
                                ChatMiniAppView(chat: ChatStore.forMiniApp(app), miniApp: app) {
                                    appChatOpenIDs.remove(tabID)
                                }
                                .id(tabID)
                                .accessibilityIdentifier("miniapp-chat-" + app.id.uuidString)
                            }
                        }
                    }
                }
            }
            .background(WorkspaceChrome.contentColor)
            // The content sits inset in the tab-bar colour, like a browser page inside its frame.
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 6).padding(.bottom, 6)
        }
        .frame(minWidth: 720, minHeight: 500)
        .overlay(alignment: .topTrailing) {
            // Drawn inside the window, under the chevron, so it never spills past the window edge.
            if menuOpen {
                ZStack(alignment: .topTrailing) {
                    Color.black.opacity(0.001).onTapGesture { menuOpen = false }
                    optionsMenu
                        .padding(.top, WorkspaceChrome.toolbarHeight - 2).padding(.trailing, 8)
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topTrailing)))
                }
                .onExitCommand { menuOpen = false }
            }
        }
        .overlay {
            if let request = contextMenu {
                GeometryReader { geometry in
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.001)
                            .onTapGesture { contextMenu = nil }
                            .onRightClick { _ in contextMenu = nil }
                        OptionsMenuSurface {
                            ForEach(request.items) { item in
                                OptionsRow(title: item.title, icon: item.icon, destructive: item.destructive) {
                                    contextMenu = nil
                                    item.action()
                                }
                            }
                        }
                        .frame(width: 200)
                        .offset(x: min(request.location.x, geometry.size.width - 208),
                                y: min(request.location.y, geometry.size.height - CGFloat(request.items.count) * 32 - 20))
                    }
                }
                .onExitCommand { contextMenu = nil }
            }
        }
        .overlay {
            if popupPage != nil {
                GeometryReader { geometry in
                    ZStack {
                        Color.black.opacity(0.45).onTapGesture { popupPage = nil }
                        OrcPopup(store: store, page: Binding(get: { popupPage ?? .settings(.chat) }, set: { popupPage = $0 }), selected: selectedApp,
                                 size: CGSize(width: min(1000, geometry.size.width - 64), height: min(680, geometry.size.height - 64))) { popupPage = nil }
                            .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    }
                }
                .onExitCommand { popupPage = nil }
            }
        }
        .overlay(alignment: .topTrailing) {
            if capabilitiesOpen, let app = selectedApp {
                ZStack(alignment: .topTrailing) {
                    Color.black.opacity(0.001).onTapGesture { capabilitiesOpen = false }
                    AppCapabilitiesPanel(app: app) {
                        capabilitiesOpen = false
                        versionsOpen = false
                        appChatOpenIDs.insert(app.id)
                        ChatStore.forMiniApp(app).send(AppCapabilitiesPanel.addPrompt)
                    }
                    .padding(.top, WorkspaceChrome.toolbarHeight - 2).padding(.trailing, 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topTrailing)))
                }
                .onExitCommand { capabilitiesOpen = false }
            }
        }
        .overlay(alignment: .topTrailing) {
            if !notices.notices.isEmpty {
                VStack(alignment: .trailing, spacing: 8) {
                    ForEach(notices.notices) { notice in
                        NoticeToast(notice: notice, open: {
                            if let id = notice.appID, let app = store.miniApp(with: id) { open(app, forceNew: false) }
                            notices.dismiss(notice.id)
                        }, dismiss: { notices.dismiss(notice.id) })
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .padding(.top, WorkspaceChrome.toolbarHeight + 4).padding(.trailing, 12)
            }
        }
        .animation(.easeOut(duration: 0.18), value: notices.notices)
        .animation(.easeOut(duration: 0.12), value: capabilitiesOpen)
        .animation(.easeOut(duration: 0.12), value: popupPage)
        .animation(.easeOut(duration: 0.12), value: menuOpen)
        .background(WorkspaceChrome.stripColor)
        .ignoresSafeArea(.container, edges: .top)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { _ in isFullScreen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in isFullScreen = false }
        .onReceive(NotificationCenter.default.publisher(for: .orcOpenSettings)) { _ in openSettings() }
        .onReceive(NotificationCenter.default.publisher(for: .orcPageMenuAction)) { note in
            guard let id = note.userInfo?["appID"] as? UUID, let raw = note.userInfo?["action"] as? String,
                  let app = store.miniApp(with: id), app.id == selectedApp?.id else { return }
            if raw == "tests" { runTests(app) } else if let action = AppAction(rawValue: raw), action.isAvailable(for: app) { perform(action, app) }
        }
        .onAppear {
            if OrcSettings.pending { openSettings() } else { searchFocused = true }
            restoreWorkspace()
            FloatingPanelController.shared.visibleMiniAppID = selectedApp?.id
            versionControl.startMonitoring(apps: { store.allMiniApps }, reload: { app in store.reloadRuntimeMiniApps(announceInChat: false); store.reloadPage(of: app) })
        }
        .onChangeCompat(of: query) { _ in highlighted = 0 }
        .onChangeCompat(of: workspace) { _ in saveWorkspace() }
        .onReceive(NotificationCenter.default.publisher(for: .orcChatSelectionChanged)) { _ in saveWorkspace() }
        .onChangeCompat(of: selectedID) { _ in
            FloatingPanelController.shared.visibleMiniAppID = selectedApp?.id
            if let app = selectedApp { Task { await versionControl.refresh(app) } }
            // The app opened last in Orc is what the closed island shows while it runs something.
            IslandService.shared.focus(selectedApp?.id)
        }
        // Coming back to Orc on an app's tab counts as opening that app too.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard (note.object as? NSWindow) !== IslandController.shared.panelWindow else { return }
            IslandService.shared.focus(selectedApp?.id)
        }
        .onChangeCompat(of: store.allMiniApps.map(\.id)) { ids in
            restoreWorkspace()
            openedTabs.removeAll { !ids.contains($0.appID) }
            appChatOpenIDs.formIntersection(openedTabs.map(\.id) + auxTabs.map(\.id))
            versionsOpenIDs.formIntersection(openedTabs.map(\.id) + auxTabs.map(\.id))
            auxTabs.removeAll { !ids.contains($0.appID) }
            if let selectedID, !tabExists(selectedID) { showLauncher() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .orcCloseTab)) { _ in
            // With a popup open, ⌘W closes the popup, not the tab under it.
            if popupPage != nil { popupPage = nil; return }
            // On the launcher with nothing else open there is no tab left to close, so ⌘W hides the window; but never
            // right after a tab closed (closing the last tab shows the launcher, and a press that follows at once
            // is not a request to hide).
            if let selectedID { lastTabClose = Date(); close(selectedID, force: true) }
            else if openedTabs.isEmpty && auxTabs.isEmpty {
                if Date().timeIntervalSince(lastTabClose) > 0.8 { FloatingPanelController.shared.hide() }
            }
            else { closeLauncher() }
        }
        .onChangeCompat(of: versionsOpen) { open in
            // The right side shows the versions or the chat, not both.
            if open, let selectedID { appChatOpenIDs.remove(selectedID) }
        }
        .onChangeCompat(of: store.requestedMiniAppID) { id in
            guard let id else { return }
            // An app a chat just wrote may not be in the list yet: read the Apps folder again before giving up.
            if store.miniApp(with: id) == nil { store.reloadRuntimeMiniApps(announceInChat: false) }
            if let app = store.miniApp(with: id) { open(app, forceNew: false) }
            else { AppLog.error("Could not open app \(id.uuidString): it is not in the Apps folder", source: "host") }
            store.requestedMiniAppID = nil
        }
        .background {
            Button("Reload App") { if let app = selectedApp, app.kind != "chat" { store.reloadPage(of: app) } }
                .keyboardShortcut("r", modifiers: .command).hidden()
            Button("Find an App", action: showLauncher)
                .keyboardShortcut("k", modifiers: .command).hidden()
            Button("Next App", action: cycleApp)
                .keyboardShortcut(.tab, modifiers: .control).hidden()
            Button("Grab a Screenshot") {
                if let app = selectedApp, let tabID = selectedID {
                    let store = app.kind == "chat" ? ChatStore.forTab(tabID) : (isAppChatOpen ? ChatStore.forMiniApp(app) : nil)
                    if let store { NotificationCenter.default.post(name: .orcGrabScreenshot, object: store) }
                }
            }
            .keyboardShortcut("s", modifiers: [.command, .shift]).hidden()
            Button("Toggle Terminal") { toggleDock(.terminal) }
                .keyboardShortcut("`", modifiers: .control).hidden()
            Button("Toggle Logs") { toggleDock(.logs) }
                .keyboardShortcut("l", modifiers: [.command, .shift]).hidden()
            Button("Keyboard Shortcuts") { menuOpen = false; popupPage = popupPage == .shortcuts ? nil : .shortcuts }
                .keyboardShortcut("/", modifiers: .command).hidden()
        }
    }

    private func tabView(_ entry: (tab: PanelTab, app: MiniAppDefinition)) -> some View {
        WorkspaceTab(title: title(of: entry.tab, app: entry.app), app: entry.app, selected: selectedID == entry.tab.id,
                     pinned: entry.tab.pinned, fill: backgrounds.color(for: entry.app.id) ?? WorkspaceChrome.contentColor, selection: tabSelection) {
            selectedID = entry.tab.id
            searchFocused = false
        } close: {
            close(entry.tab.id)
        }
        .onDrag {
            draggingTab = entry.tab.id
            return NSItemProvider(object: entry.tab.id.uuidString as NSString)
        } preview: {
            // The tabs reorder live under the pointer, so no floating copy of the pill follows it.
            Color.clear.frame(width: 1, height: 1)
        }
        .onDrop(of: [.text], delegate: TabReorderDelegate(target: entry.tab, tabs: $openedTabs, dragging: $draggingTab, onMoved: {}))
        .onRightClick { point in
            // Only what belongs to the tab; the app's own actions are in the options menu.
            var items: [OptionsItem] = []
            if entry.app.kind != "chat" {
                items.append(OptionsItem(title: "Reload", icon: "arrow.clockwise") { store.reloadPage(of: entry.app) })
                if entry.app.runtimeFolderPath != nil {
                    items.append(OptionsItem(title: "Run Tests", icon: "checkmark.seal") { runTests(entry.app) })
                }
            }
            items.append(OptionsItem(title: entry.tab.pinned ? "Unpin Tab" : "Pin Tab", icon: entry.tab.pinned ? "pin.slash" : "pin") { togglePin(entry.tab.id) })
            contextMenu = ContextMenuRequest(location: point, items: items)
        }
        .id(entry.tab.id)
        .transition(.asymmetric(insertion: .scale(scale: 0.9, anchor: .bottom).combined(with: .opacity),
                                removal: .scale(scale: 0.92, anchor: .bottom).combined(with: .opacity)))
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            if !isFullScreen { Color.clear.frame(width: WorkspaceChrome.trafficLightsWidth - 18, height: 1) }
            GeometryReader { strip in
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .bottom, spacing: 4) {
                        let pinnedEntries = openedApps.filter { $0.tab.pinned }
                        if !pinnedEntries.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(pinnedEntries, id: \.tab.id) { entry in tabView(entry) }
                            }
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(WorkspaceChrome.pinnedGroupColor, in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                            .padding(.bottom, 6).padding(.trailing, 4)
                        }
                        ForEach(openedApps.filter { !$0.tab.pinned }, id: \.tab.id) { entry in tabView(entry) }
                        ForEach(auxTabs) { tab in
                            WorkspaceTab(title: tab.kind == .editor ? "\(store.miniApp(with: tab.appID)?.name ?? "App") files" : (tab.path as NSString).lastPathComponent,
                                         app: nil, symbol: tab.kind == .editor ? "chevron.left.forwardslash.chevron.right" : "plusminus", selected: selectedID == tab.id,
                                         selection: tabSelection, select: { selectedID = tab.id; searchFocused = false }, close: { close(tab.id) })
                                .id(tab.id)
                        }
                        if launcherOpen {
                            WorkspaceTab(title: "New tab", app: nil, selected: selectedID == nil,
                                         selection: tabSelection, select: showLauncher, close: closeLauncher)
                                .id("launcher")
                        }
                        Button(action: newTab) {
                            Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(ChromeButtonStyle())
                        .help(launcherOpen ? "Go to the new tab · ⌘T" : "New launcher tab · ⌘T")
                        .accessibilityLabel("New launcher tab")
                        .keyboardShortcut("t", modifiers: .command)
                        .padding(.bottom, 5).padding(.leading, 2)
                        .id("new-tab-button")
                    }
                    .animation(OrcMotion.tab, value: selectedID)
                    .animation(OrcMotion.tab, value: openedTabs.map(\.id))
                    .frame(minWidth: strip.size.width, minHeight: WorkspaceChrome.toolbarHeight,
                           maxHeight: WorkspaceChrome.toolbarHeight, alignment: .bottomLeading)
                    // Empty strip space moves the window and zooms it on double-click, like a title bar.
                    .background(WindowDragArea())
                }
                .onChangeCompat(of: selectedID) { id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                    else { proxy.scrollTo("new-tab-button", anchor: .trailing) }
                }
            }
            }
            ForEach(AppAction.allCases.filter { pinnedActions.contains($0) && $0.isAvailable(for: selectedApp) }) { action in
                toolbarButton(action)
            }
            Button { menuOpen.toggle() } label: {
                Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(menuOpen ? Color.primary : Color.secondary)
                    .frame(width: 32, height: 32)
            }
            .help("Orc and app options")
            .accessibilityLabel("Orc and app options")
        }
        .buttonStyle(ChromeButtonStyle())
        .padding(.horizontal, 12).frame(height: WorkspaceChrome.toolbarHeight)
        .background(WindowDragArea())
        .background(WorkspaceChrome.stripColor)
    }

    private var pinnedActions: Set<AppAction> { AppAction.decode(pinnedRaw) }

    private func togglePin(_ action: AppAction) {
        var pinned = pinnedActions
        if pinned.contains(action) { pinned.remove(action) } else { pinned.insert(action) }
        pinnedRaw = AppAction.encode(pinned)
    }

    /// One action of the selected app, run from the options menu or from its pinned button in the toolbar.
    private func perform(_ action: AppAction, _ app: MiniAppDefinition) {
        switch action {
        case .files: toggleEditor(app)
        case .versions: versionsOpen.toggle()
        case .chat: toggleAppChat()
        case .tools: capabilitiesOpen = true
        case .logs: toggleDock(.logs)
        case .terminal: toggleDock(.terminal)
        case .inspect: (AppToolRunner.webView(for: app.id) as? OrcWebView)?.showInspector()
        case .clone: clone(app)
        case .folder:
            if let path = app.runtimeFolderPath { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
        }
    }

    /// Opens the bottom dock on a tab, or closes it when that tab is already showing.
    private func toggleDock(_ tab: DockTab) {
        if dockOpen && dockTab == tab { dockOpen = false } else { dockTab = tab; dockOpen = true }
    }

    private func isActive(_ action: AppAction) -> Bool {
        switch action {
        case .files: return selectedEditorApp?.id == selectedApp?.id && selectedApp != nil
        case .versions: return versionsOpen
        case .chat: return isAppChatOpen && !versionsOpen && selectedApp != nil
        case .tools: return capabilitiesOpen
        case .logs: return dockOpen && dockTab == .logs
        case .terminal: return dockOpen && dockTab == .terminal
        case .clone, .folder, .inspect: return false
        }
    }

    @ViewBuilder
    private func toolbarButton(_ action: AppAction) -> some View {
        switch action {
        case .versions:
            if let app = selectedApp {
                let repo = versionControl.state(for: app)
                Button { perform(.versions, app) } label: {
                    GitHubMark()
                        .fill(repo.updateAvailable ? Color.blue : (repo.hasChanges ? Color.orange : Color.secondary))
                        .frame(width: 17, height: 17)
                        .frame(width: 32, height: 32)
                        // Open state: a grey plate, like the other toolbar buttons.
                        .background(Color.primary.opacity(versionsOpen ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(alignment: .topTrailing) {
                            if repo.hasChanges || repo.updateAvailable {
                                Circle().fill(repo.updateAvailable ? Color.blue : Color.orange).frame(width: 7, height: 7).offset(x: -4, y: 4)
                            }
                        }
                }
                .help("Versions and GitHub · \(repo.versionLabel)")
                .accessibilityLabel("Versions and GitHub")
            }
        default:
            Button {
                if let app = selectedApp { perform(action, app) }
            } label: {
                Image(systemName: action.icon)
                    .font(.system(size: 15))
                    .foregroundStyle(isActive(action) ? Color.primary : Color.secondary)
                    .frame(width: 32, height: 32)
                    // Open state: a grey plate, not an accent colour.
                    .background(Color.primary.opacity(isActive(action) ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .topTrailing) {
                        if action == .chat, let state = selectedApp.flatMap({ chatActivity.states[$0.id] }) { AppChatStatusBadge(state: state).offset(x: -4, y: 4) }
                    }
            }
            .disabled(selectedApp == nil)
            .help(chatHelp(action) ?? selectedApp.map { action.help(for: $0) } ?? (action == .chat ? "Open an app to start its dedicated chat" : action.title))
            .accessibilityLabel(action.title)
        }
    }

    /// Menu rows show the same state as the toolbar buttons: the GitHub mark's colour, the chat's mark.
    private func menuIconTint(_ action: AppAction, _ app: MiniAppDefinition) -> Color? {
        guard action == .versions else { return nil }
        let repo = versionControl.state(for: app)
        return repo.updateAvailable ? .blue : repo.hasChanges ? .orange : nil
    }

    private func menuIconMark(_ action: AppAction, _ app: MiniAppDefinition) -> AnyView? {
        switch action {
        case .chat:
            return chatActivity.states[app.id].map { AnyView(AppChatStatusBadge(state: $0)) }
        case .versions:
            let repo = versionControl.state(for: app)
            guard repo.hasChanges || repo.updateAvailable else { return nil }
            return AnyView(Circle().fill(repo.updateAvailable ? Color.blue : Color.orange).frame(width: 6, height: 6))
        default: return nil
        }
    }

    private func chatHelp(_ action: AppAction) -> String? {
        guard action == .chat, let state = selectedApp.flatMap({ chatActivity.states[$0.id] }) else { return nil }
        switch state {
        case .running: return "Chat is answering"
        case .replied: return "Chat replied"
        case .failed: return "Chat reply failed"
        }
    }

    /// Whether the options menu starts with the selected app's own actions.
    private var hasAppSection: Bool { selectedApp.map { $0.kind != "chat" } ?? false }

    /// The options popover: the selected app's actions first, then Orc's own.
    private var optionsMenu: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let app = selectedApp, app.kind != "chat" {
                OptionsSectionTitle(title: app.name)
                ForEach(AppAction.allCases.filter { $0.isAvailable(for: app) }) { action in
                    OptionsPinnableRow(
                        title: action.menuTitle, icon: action.icon, pinned: pinnedActions.contains(action),
                        // The app's section shows no shortcuts (they are in Keyboard Shortcuts); only how many tools the app offers.
                        trailing: action == .tools ? (app.runtimeWebManifest?.tools?.count).flatMap { $0 > 0 ? String($0) : nil } : nil,
                        iconTint: menuIconTint(action, app), iconMark: menuIconMark(action, app),
                        action: { menuOpen = false; perform(action, app) },
                        togglePin: { togglePin(action) }
                    )
                }
                let zones = app.runtimeWebManifest?.zoneSummary() ?? []
                if !zones.isEmpty {
                    HStack(spacing: 6) {
                        Text("Zones").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        ForEach(Array(zones.enumerated()), id: \.offset) { _, row in
                            Image(systemName: row.icon).font(.system(size: 11)).foregroundStyle(.secondary)
                                .frame(width: 24, height: 22)
                                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                                .help("\(app.name) shows in \(row.zone) on \(row.devices)")
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                }
                OptionsRow(title: "Delete App", icon: "trash", destructive: true) { menuOpen = false; store.deleteMiniApp(app) }
                Divider().padding(.vertical, 6).padding(.horizontal, 8)
            }
            OptionsSectionTitle(title: "Orc")
            OptionsRow(title: "Settings…", icon: "gearshape", trailing: "⌘,") { menuOpen = false; openSettings() }
            // With an app open, Logs, Terminal and the apps folder are already in its section above.
            if !hasAppSection {
                OptionsRow(title: "Open Apps Folder", icon: "folder.badge.gearshape") { menuOpen = false; store.openRuntimeMiniAppsFolder() }
                OptionsRow(title: "Logs", icon: "text.alignleft", trailing: AppAction.logs.shortcut) { menuOpen = false; dockTab = .logs; dockOpen = true }
                OptionsRow(title: "Terminal", icon: "terminal", trailing: AppAction.terminal.shortcut) { menuOpen = false; dockTab = .terminal; dockOpen = true }
            }
            OptionsRow(title: "Keyboard Shortcuts", icon: "keyboard", trailing: "⌘/") { menuOpen = false; popupPage = .shortcuts }
        }
        .modifier(OptionsMenuChrome())
        .frame(width: 240)
    }

    private var launcher: some View {
        ScrollViewReader { proxy in launcherContent
            .onChangeCompat(of: highlighted) { _ in
                if let id = highlightedApp?.id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
            }
        }
    }

    private var launcherContent: some View {
        ScrollView {
            VStack(alignment: .center, spacing: 24) {
                LauncherComposer(
                    settings: store.settings, mode: $launcherMode, draft: $launcherDraft, query: $query,
                    searchFocused: $searchFocused,
                    moveHighlight: { moveHighlight($0) },
                    openHighlighted: { if let app = highlightedApp { open(app, forceNew: app.kind == "chat") } },
                    create: { prompt, worker, model in createApp(prompt: prompt, worker: worker, model: model) },
                    importRepository: { try await importRepository($0) })
                    .frame(maxWidth: 560)
                    .padding(.top, 14)
                if filteredApps.isEmpty {
                    CompatEmptyState(title: store.allMiniApps.isEmpty ? "No apps yet" : "No matching apps", systemImage: "square.grid.2x2", description: store.allMiniApps.isEmpty ? "Open the apps folder to add an app." : "Try another name.")
                } else {
                    VStack(alignment: .leading, spacing: 22) {
                        ForEach(launcherSections) { section in launcherSectionView(section) }
                    }
                }
            }
            .padding(.horizontal, 28).padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func launcherSectionView(_ section: LauncherSection) -> some View {
        let canDrop = section.kind != .core
        let targeted = launcherDropTarget == section.id && canDrop
        VStack(alignment: .leading, spacing: 10) {
            if let group = section.group {
                HStack(spacing: 6) {
                    Image(systemName: "folder").font(.system(size: 11))
                    Text(group.name).font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(.secondary)
                .padding(.leading, 6)
                .contentShape(Rectangle())
                .onDrag {
                    launcherDrag = .group(group.id)
                    return NSItemProvider(object: group.id.uuidString as NSString)
                }
                .onRightClick { point in
                    contextMenu = ContextMenuRequest(location: point, items: groupEditItems(group))
                }
                .help("Drag to reorder groups")
            } else if section.kind == .other, !groupStore.groups.isEmpty {
                Text("Other").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 6)
            }
            if section.apps.isEmpty {
                Text("Drop apps here").font(.system(size: 12)).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 116, maximum: 140), spacing: 22)], spacing: 22) {
                    ForEach(section.apps) { app in launcherCard(app, in: section) }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.accentColor.opacity(targeted ? 0.07 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.accentColor.opacity(targeted ? 0.35 : 0), lineWidth: 1))
        .animation(.easeOut(duration: 0.15), value: targeted)
        .onDrop(of: [.plainText], isTargeted: Binding(
            get: { launcherDropTarget == section.id },
            set: { if $0 { launcherDropTarget = section.id } else if launcherDropTarget == section.id { launcherDropTarget = nil } }
        )) { _ in
            defer { launcherDrag = nil; launcherDropTarget = nil }
            guard canDrop, let drag = launcherDrag else { return false }
            switch (drag, section.kind) {
            case (.app(let id), .group):
                if let group = section.group { groupStore.move(id, to: group) }
            case (.app(let id), .other):
                groupStore.remove(id)
            case (.group(let id), .group(let target)):
                groupStore.moveGroup(id, past: target)
            default:
                return false
            }
            return true
        }
    }

    private func launcherCard(_ app: MiniAppDefinition, in section: LauncherSection) -> some View {
        LauncherCard(app: app, highlighted: app.id == highlightedApp?.id) { open(app, forceNew: app.kind == "chat") }
            .id(app.id)
            .modifier(LauncherAppDrag(app: app) { launcherDrag = .app(app.id) })
            .modifier(LauncherAppReorderDrop(enabled: !app.isCoreApp && section.kind != .core, drag: $launcherDrag) { dragged in
                var group: UUID?
                if case .group(let id) = section.kind { group = id }
                groupStore.moveApp(dragged, before: app.id, in: group, siblings: section.apps.map(\.id))
                launcherDropTarget = nil
            })
            .onRightClick { point in
                var items = [OptionsItem(title: "Open", icon: "arrow.up.forward.app") { open(app, forceNew: false) }]
                if app.kind == "chat" {
                    items.append(OptionsItem(title: "Open in New Tab", icon: "plus.square") { open(app, forceNew: true) })
                }
                if !app.isCoreApp {
                    items.append(OptionsItem(title: "Clone App", icon: "plus.square.on.square") { clone(app) })
                    items.append(OptionsItem(title: "Add to Group", icon: "folder.badge.plus") {
                        DispatchQueue.main.async { contextMenu = ContextMenuRequest(location: point, items: groupItems(for: app)) }
                    })
                    items.append(OptionsItem(title: "Delete App", icon: "trash", destructive: true) { store.deleteMiniApp(app) })
                }
                contextMenu = ContextMenuRequest(location: point, items: items)
            }
    }

    /// Opens a chat tab and starts it with the app request, using the provider and model picked in the launcher.
    private func createApp(prompt: String, worker: WorkerKind, model: String) {
        guard let chat = store.allMiniApps.first(where: { $0.kind == "chat" }) else { return }
        open(chat, forceNew: true)
        guard let id = selectedID else { return }
        let chats = ChatStore.forTab(id)
        chats.newChat(forceNew: true)
        chats.setConversationWorker(worker)
        chats.selectModel(model)
        chats.send(prompt)
        launcherDraft.prompt = ""
        launcherDraft.island = false
    }

    private func importRepository(_ input: String) async throws {
        let app = try await GitHubAppImport.install(input, store: store) { manifest in
            let alert = NSAlert()
            alert.messageText = "Import \(manifest.name)?"
            let permissions = manifest.permissions.map(\.rawValue).sorted().joined(separator: ", ")
            alert.informativeText = "This app comes from GitHub and runs on your Mac."
                + (permissions.isEmpty ? " It asks for no special permissions." : " It asks for: \(permissions).")
            alert.addButton(withTitle: "Import")
            alert.addButton(withTitle: "Cancel")
            return alert.runModal() == .alertFirstButtonReturn
        }
        if let app {
            launcherDraft.repository = ""
            open(app, forceNew: false)
        }
    }

    /// Second menu of "Add to Group": pick or create a group, and edit the app's current one.
    private func groupItems(for app: MiniAppDefinition) -> [OptionsItem] {
        let current = groupStore.group(of: app.id)
        var items: [OptionsItem] = groupStore.groups.map { group in
            OptionsItem(title: group.name, icon: group.id == current?.id ? "checkmark" : "folder") {
                groupStore.move(app.id, to: group)
            }
        }
        items.append(OptionsItem(title: "New Group…", icon: "plus") {
            if let name = promptForName(title: "New group", message: "Name the group for \(app.name).", initial: ""),
               let group = groupStore.addGroup(named: name) { groupStore.move(app.id, to: group) }
        })
        if let current {
            items.append(OptionsItem(title: "Remove from \(current.name)", icon: "folder.badge.minus") { groupStore.remove(app.id) })
            items.append(contentsOf: groupEditItems(current))
        }
        return items
    }

    private func groupEditItems(_ group: AppGroup) -> [OptionsItem] {
        [OptionsItem(title: "Rename Group…", icon: "pencil") {
            if let name = promptForName(title: "Rename group", message: "New name for \(group.name).", initial: group.name) {
                groupStore.rename(group, to: name)
            }
        },
         OptionsItem(title: "Delete Group", icon: "trash", destructive: true) { groupStore.delete(group) }]
    }

    /// A small name dialog; nil when cancelled or empty.
    private func promptForName(title: String, message: String, initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private var highlightedApp: MiniAppDefinition? {
        let apps = filteredApps
        return apps.indices.contains(highlighted) ? apps[highlighted] : apps.first
    }

    /// Tab (+1) and Shift-Tab (-1) walk through the cards while the search field keeps the keyboard focus.
    private func moveHighlight(_ step: Int) {
        let count = filteredApps.count
        guard count > 0 else { return }
        highlighted = ((highlighted + step) % count + count) % count
    }

    /// ⌘T and the plus button: open the launcher tab, or switch to it when it is already open (there is only one).
    private func newTab() {
        if launcherOpen {
            selectedID = nil
            searchFocused = true
        } else {
            showLauncher()
        }
    }

    private func showLauncher() {
        launcherOpen = true
        query = ""
        highlighted = 0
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

    /// Copies the app, opens the copy and shows its chat so the user can say what to change.
    private func clone(_ app: MiniAppDefinition) {
        do {
            let copy = try store.cloneMiniApp(app)
            open(copy, forceNew: false)
            if let id = selectedID { appChatOpenIDs.insert(id) }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not clone \(app.name)"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private func closeLauncher() {
        guard let last = openedTabs.last?.id ?? auxTabs.last?.id else { return }
        launcherOpen = false
        selectedID = last
        searchFocused = false
    }

    // MARK: Workspace persistence

    private static let workspaceKey = "OrcWorkspace"
    private static let pinnedKey = "OrcPinnedTabs"

    /// What a relaunch brings back. Tabs have new ids every launch, so these refer to each other by position.
    private struct SavedWorkspace: Codable, Equatable {
        struct Tab: Codable, Equatable { var appID: UUID; var pinned: Bool; var chat: Bool; var versions: Bool; var chatID: UUID? = nil }
        struct Aux: Codable, Equatable { var editor: Bool; var appID: UUID; var path: String; var chat: Bool; var versions: Bool }
        var tabs: [Tab]
        var aux: [Aux]
        var settings: Bool
        var launcher: Bool
        /// "tab:2", "aux:0", "settings" or "launcher".
        var selected: String
    }

    private var workspace: SavedWorkspace {
        var selected = "launcher"
        if let id = selectedID {
            if let index = openedTabs.firstIndex(where: { $0.id == id }) { selected = "tab:\(index)" }
            else if let index = auxTabs.firstIndex(where: { $0.id == id }) { selected = "aux:\(index)" }
        }
        return SavedWorkspace(
            tabs: openedTabs.map { .init(appID: $0.appID, pinned: $0.pinned, chat: appChatOpenIDs.contains($0.id), versions: versionsOpenIDs.contains($0.id), chatID: ChatStore.selectedConversation(forTab: $0.id)) },
            aux: auxTabs.map { .init(editor: $0.kind == .editor, appID: $0.appID, path: $0.path, chat: appChatOpenIDs.contains($0.id), versions: versionsOpenIDs.contains($0.id)) },
            settings: false, launcher: launcherOpen, selected: selected)
    }

    private func saveWorkspace() {
        guard restoredWorkspace, let data = try? JSONEncoder().encode(workspace) else { return }
        UserDefaults.standard.set(data, forKey: Self.workspaceKey)
    }

    private func togglePin(_ id: UUID) {
        guard let index = openedTabs.firstIndex(where: { $0.id == id }) else { return }
        openedTabs[index].pinned.toggle()
        openedTabs = openedTabs.filter(\.pinned) + openedTabs.filter { !$0.pinned }
    }

    /// The tabs, their order, the selected one and each tab's sidebars come back after a relaunch, once the apps have loaded.
    private func restoreWorkspace() {
        guard !restoredWorkspace, !store.allMiniApps.isEmpty else { return }
        restoredWorkspace = true
        let defaults = UserDefaults.standard
        guard let data = defaults.data(forKey: Self.workspaceKey), let saved = try? JSONDecoder().decode(SavedWorkspace.self, from: data) else {
            // Before whole workspaces were saved, only the pinned tabs were.
            let ids = (defaults.stringArray(forKey: Self.pinnedKey) ?? []).compactMap(UUID.init)
            let restored = ids.filter { store.miniApp(with: $0) != nil }.map { PanelTab(appID: $0, pinned: true) }
            guard !restored.isEmpty else { return }
            openedTabs = restored + openedTabs
            if selectedID == nil { selectedID = restored.first?.id; launcherOpen = false }
            return
        }
        guard openedTabs.isEmpty, auxTabs.isEmpty else { return }
        var restoredIDs: [String: UUID] = [:]
        var tabs: [PanelTab] = []
        for (index, item) in saved.tabs.enumerated() where store.miniApp(with: item.appID) != nil {
            let tab = PanelTab(appID: item.appID, pinned: item.pinned)
            tabs.append(tab)
            restoredIDs["tab:\(index)"] = tab.id
            if let chatID = item.chatID { ChatStore.pendingSelections[tab.id] = chatID }
            if item.chat { appChatOpenIDs.insert(tab.id) }
            if item.versions { versionsOpenIDs.insert(tab.id) }
        }
        // Diffs describe changes that may be gone, so only editors come back.
        var aux: [AuxTab] = []
        for (index, item) in saved.aux.enumerated() where item.editor && store.miniApp(with: item.appID)?.runtimeFolderPath != nil {
            let tab = AuxTab(kind: .editor, appID: item.appID)
            aux.append(tab)
            restoredIDs["aux:\(index)"] = tab.id
            if item.chat { appChatOpenIDs.insert(tab.id) }
            if item.versions { versionsOpenIDs.insert(tab.id) }
        }
        openedTabs = tabs
        auxTabs = aux
        // Settings used to be a tab; an old saved one is dropped.
        launcherOpen = saved.launcher || (tabs.isEmpty && aux.isEmpty)
        if let id = restoredIDs[saved.selected] { selectedID = id }
        else if saved.selected == "launcher", launcherOpen { selectedID = nil }
        else { selectedID = tabs.last?.id ?? aux.last?.id }
        if selectedID != nil || !launcherOpen { searchFocused = false }
    }

    /// `force` closes a pinned tab too (⌘W); the close button and shift-⌘W keep pinned tabs.
    private func tabExists(_ id: UUID) -> Bool {
        openedTabs.contains { $0.id == id } || auxTabs.contains { $0.id == id }
    }

    /// Runs the app's tests and reports the outcome as a notice.
    private func runTests(_ app: MiniAppDefinition) {
        guard !AppTestRunner.isRunning(app.id) else { return }
        AppNotices.shared.post(title: "\(app.name): running tests", body: "Orc checks the code and runs the app's tests.", appID: app.id, appName: app.name)
        AppTestCenter.shared.runByHand(app)
    }

    /// Settings open in the popup, over whatever tab is showing.
    private func openSettings() {
        OrcSettings.pending = false
        defer { OrcSettings.preferApp = false }
        if OrcSettings.preferApp, OrcSettings.section == nil, let app = selectedApp, app.kind != "chat" {
            popupPage = .appSettings
            searchFocused = false
            return
        }
        popupPage = .settings(OrcSettings.section ?? { if case .settings(let current)? = popupPage { current } else { .chat } }())
        OrcSettings.section = nil
        searchFocused = false
    }

    private func close(_ id: UUID, force: Bool = false) {
        if let index = auxTabs.firstIndex(where: { $0.id == id }) {
            if auxTabs[index].kind == .editor {
                guard FileEditorModel.model(for: id, folder: URL(fileURLWithPath: store.miniApp(with: auxTabs[index].appID)?.runtimeFolderPath ?? "/", isDirectory: true)).confirmClose() else { return }
                FileEditorModel.release(id)
            }
            let tab = auxTabs.remove(at: index)
            appChatOpenIDs.remove(id)
            versionsOpenIDs.remove(id)
            if selectedID == id {
                // Back to the app the changes belong to.
                if let owner = openedTabs.first(where: { $0.appID == tab.appID }) ?? openedTabs.last { selectedID = owner.id }
                else if let other = auxTabs.last { selectedID = other.id }
                else { showLauncher() }
            }
            return
        }
        guard let index = openedTabs.firstIndex(where: { $0.id == id }), force || !openedTabs[index].pinned else { return }
        openedTabs.remove(at: index)
        appChatOpenIDs.remove(id)
        versionsOpenIDs.remove(id)
        ChatStore.releaseTab(id)
        if selectedID == id {
            selectedID = openedTabs.isEmpty ? nil : openedTabs[min(index, openedTabs.count - 1)].id
        }
        let orphaned = auxTabs.filter { diff in !openedTabs.contains { $0.appID == diff.appID } }.map(\.id)
        orphaned.forEach { FileEditorModel.release($0) }
        auxTabs.removeAll { orphaned.contains($0.id) }
        appChatOpenIDs.subtract(orphaned)
        versionsOpenIDs.subtract(orphaned)
        if let current = selectedID, !tabExists(current) {
            selectedID = openedTabs.last?.id ?? auxTabs.last?.id
        }
        if openedTabs.isEmpty && auxTabs.isEmpty { showLauncher() }
    }

    /// Shows one unsaved file's changes in a tab of its own, reusing the tab if it is already open.
    private func openDiff(_ app: MiniAppDefinition, _ change: AppFileChange) {
        if let existing = auxTabs.first(where: { $0.kind == .diff && $0.appID == app.id && $0.path == change.path }) {
            selectedID = existing.id
        } else {
            let tab = AuxTab(kind: .diff, appID: app.id, path: change.path)
            auxTabs.append(tab)
            selectedID = tab.id
        }
        searchFocused = false
    }

    /// The Files button: shows the editor, and from the editor goes back to the app's own tab. The editor stays open behind it.
    private func toggleEditor(_ app: MiniAppDefinition) {
        if selectedEditorApp?.id == app.id, let owner = openedTabs.first(where: { $0.appID == app.id }) {
            selectedID = owner.id
            searchFocused = false
        } else {
            openEditor(app)
        }
    }

    /// Opens the app's file editor in a tab (one per app), optionally with a file already open.
    private func openEditor(_ app: MiniAppDefinition, path: String? = nil) {
        guard let folder = app.runtimeFolderPath else { return }
        let tab = auxTabs.first(where: { $0.kind == .editor && $0.appID == app.id }) ?? {
            let created = AuxTab(kind: .editor, appID: app.id)
            auxTabs.append(created)
            return created
        }()
        selectedID = tab.id
        searchFocused = false
        if let path { FileEditorModel.model(for: tab.id, folder: URL(fileURLWithPath: folder, isDirectory: true)).open(path) }
    }

    private func cycleApp() {
        let tabs: [UUID?] = openedTabs.map { Optional($0.id) } + auxTabs.map { Optional($0.id) } + (launcherOpen ? [nil] : [])
        guard !tabs.isEmpty else { showLauncher(); return }
        let index = tabs.firstIndex(of: selectedID).map { ($0 + 1) % tabs.count } ?? 0
        selectedID = tabs[index]
        searchFocused = selectedID == nil
    }

}

private struct WorkspaceTab: View {
    let title: String
    let app: MiniAppDefinition?
    /// Icon for a tab that has no app (the launcher, a diff).
    var symbol = "square.grid.2x2"
    let selected: Bool
    var pinned = false
    var fill: Color = WorkspaceChrome.contentColor
    var selection: Namespace.ID?
    let select: () -> Void
    let close: () -> Void
    @State private var hovering = false

    var body: some View {
        Group { pinned ? AnyView(pinnedBody) : AnyView(regularBody) }
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }

    /// Icon only, inside the pinned group; the selected one gets a border in the app's own colour.
    private var pinnedBody: some View {
        Button(action: select) {
            Group {
                if let app { AppGlyph(app: app, size: 26, iconScale: 0.44, tile: false) } else { Image(systemName: symbol).frame(width: 26, height: 26) }
            }
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 8).fill(AppTint.color(for: app?.tintKey ?? "").opacity(0.2))
                }
            }
            .overlay {
                // The border hugs the icon tile itself.
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? AppTint.color(for: app?.tintKey ?? "").opacity(0.9) : Color.clear, lineWidth: 1.5)
            }
            .opacity(selected || hovering ? 1 : 0.8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title).accessibilityLabel("Switch to \(title)")
    }

    /// The selected tab is the colour of the content below it, so the two read as one surface.
    private var regularBody: some View {
        HStack(spacing: 0) {
            Button(action: select) {
                HStack(spacing: 7) {
                    if let app { AppGlyph(app: app, size: 18, iconScale: 0.62, tile: false) }
                    else { Image(systemName: symbol).frame(width: 20) }
                    Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                }
                .padding(.leading, 10).padding(.trailing, 4)
                .frame(height: WorkspaceChrome.toolbarHeight - 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(title).accessibilityLabel("Switch to \(title)")
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .medium))
                    .foregroundStyle(hovering || selected ? .primary : .secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close \(title)").accessibilityLabel("Close \(title)")
        }
        .padding(.trailing, 2)
        // The label sits 2pt higher than the tab shape's centre, which reads as centred under the flared edge.
        .offset(y: -2)
        .opacity(selected ? 1 : hovering ? 0.85 : 0.55)
        .background {
            if selected {
                if let selection {
                    TopRoundedShape(radius: 12, flare: 12).fill(fill).padding(.horizontal, -12)
                        .matchedGeometryEffect(id: "selected-tab", in: selection)
                } else {
                    TopRoundedShape(radius: 12, flare: 12).fill(fill).padding(.horizontal, -12)
                }
            } else if hovering {
                RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)).padding(.vertical, 2)
            }
        }
    }
}

/// A tab outline with rounded top corners and small concave flares at the bottom that blend it into the content.
/// `rect` includes `flare` points of room at each side.
private struct TopRoundedShape: Shape {
    var radius: CGFloat
    var flare: CGFloat
    func path(in rect: CGRect) -> Path {
        let l = rect.minX + flare, r = rect.maxX - flare
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addArc(tangent1End: CGPoint(x: l, y: rect.maxY), tangent2End: CGPoint(x: l, y: rect.maxY - flare), radius: flare)
        p.addLine(to: CGPoint(x: l, y: rect.minY + radius))
        p.addArc(tangent1End: CGPoint(x: l, y: rect.minY), tangent2End: CGPoint(x: l + radius, y: rect.minY), radius: radius)
        p.addLine(to: CGPoint(x: r - radius, y: rect.minY))
        p.addArc(tangent1End: CGPoint(x: r, y: rect.minY), tangent2End: CGPoint(x: r, y: rect.minY + radius), radius: radius)
        p.addLine(to: CGPoint(x: r, y: rect.maxY - flare))
        p.addArc(tangent1End: CGPoint(x: r, y: rect.maxY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: flare)
        p.closeSubpath()
        return p
    }
}

private struct LauncherCard: View {
    let app: MiniAppDefinition
    var highlighted = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                AppGlyph(app: app, size: 58)
                Text(app.name).font(.system(size: 12, weight: .medium))
                    .lineLimit(1).truncationMode(.tail)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12).padding(.horizontal, 6)
            .background(Color.primary.opacity(highlighted ? 0.08 : hovering ? 0.045 : 0), in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.primary.opacity(highlighted ? 0.18 : 0), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .help(app.details)
        .accessibilityLabel("Open \(app.name)")
    }
}

/// An app's icon: an SF Symbol name, or (when it is not one) the text itself, such as an emoji.
struct AppIconImage: View {
    let name: String
    var body: some View {
        if NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil { Image(systemName: name) } else { Text(name) }
    }
}

extension MiniAppDefinition {
    /// What an app's colour is keyed by: its folder name, else its runtime id, else its name.
    var tintKey: String {
        if let folder = runtimeFolderPath, !folder.isEmpty { return (folder as NSString).lastPathComponent }
        return runtimeID ?? name
    }
}

/// A stable colour per app, from a fixed set of hues (no purples), so the same app looks the same on every Mac.
enum AppTint {
    /// A hue chosen by hand for each installed app (keyed by its folder name), so neighbours in the launcher never look alike.
    /// Apps without an entry fall back to a hash.
    private static let assigned: [String: CGFloat] = [
        "clipboard-history": 0.63, "contrast-checker": 0.91, "docker-manager": 0.55, "heavy-process": 0.00,
        "image-minifier": 0.39, "instagram-video": 0.94, "light-music": 0.47, "montazh": 0.06, "mov-to-mp4": 0.09,
        "notes": 0.12, "photo-editor": 0.97, "pomodoro": 0.03, "running-apps": 0.31, "storage": 0.59,
        "token-usage": 0.66, "varta": 0.35, "work-timer": 0.43, "youtube-downloader": 0.51, "zapis-ekrana": 0.00,
        "zmiyka": 0.91,
    ]

    private static let hues: [CGFloat] = [0.01, 0.07, 0.12, 0.17, 0.30, 0.40, 0.47, 0.53, 0.58, 0.63, 0.90, 0.95]

    static func hue(for key: String) -> CGFloat {
        if let hue = assigned[key] { return hue }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
        return hues[Int(hash % UInt64(hues.count))]
    }

    static func color(for key: String) -> Color {
        let hue = hue(for: key)
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(hue: hue, saturation: 0.55, brightness: 0.98, alpha: 1)
                : NSColor(hue: hue, saturation: 0.75, brightness: 0.68, alpha: 1)
        })
    }
}

/// An app's own icon: `icon.svg` or `icon.png` in its folder (tile included), drawn as it is.
private enum AppIconArtwork {
    private static var cache: [String: NSImage] = [:]
    static func image(folder: String?) -> NSImage? {
        guard let folder else { return nil }
        let svg = (folder as NSString).appendingPathComponent("icon.svg")
        let path = FileManager.default.fileExists(atPath: svg) ? svg : (folder as NSString).appendingPathComponent("icon.png")
        guard let stamp = ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date)?.timeIntervalSince1970 else { return nil }
        let key = "\(path)#\(stamp)"
        if let hit = cache[key] { return hit }
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        cache[key] = image
        return image
    }
}

private struct AppGlyph: View {
    let app: MiniAppDefinition
    let size: CGFloat
    var iconScale: CGFloat = 0.43
    var tile = true
    private var tint: Color { AppTint.color(for: app.tintKey) }
    var body: some View {
        if tile, let artwork = AppIconArtwork.image(folder: app.runtimeFolderPath) {
            Image(nsImage: artwork).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
        AppIconImage(name: app.icon.isEmpty ? "square.stack.3d.up" : app.icon)
            .font(.system(size: size * iconScale, weight: .medium))
            .foregroundStyle(tint).frame(width: size, height: size)
            .background(tint.opacity(tile ? 0.17 : 0), in: RoundedRectangle(cornerRadius: size * 0.27))
        }
    }
}

private struct MiniAppContent: View {
    @ObservedObject var store: AppStore
    var miniApp: MiniAppDefinition
    var tabID: UUID
    /// The selected tab; background tabs stay alive but must not take the mouse.
    var isActive = true
    @State private var promptInput = ""
    var body: some View { appContent(miniApp) }
    @ViewBuilder
    private func appContent(_ miniApp: MiniAppDefinition) -> some View {
        if miniApp.runtimeWebManifest != nil {
            RuntimeWebAppHostView(store: store, miniApp: miniApp, isActive: isActive)
        } else {
        switch miniApp.kind {
        case "chat":
            ChatMiniAppView(chat: ChatStore.forTab(tabID))
        default:
            PromptMiniAppFullView(store: store, miniApp: miniApp, input: $promptInput)
                .padding(12)
        }
        }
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
                .buttonStyle(PrimaryButtonStyle())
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


/// The app chat button's corner mark: a small spinning ring while it answers, a dot for an unread reply (blue) or failure (red).
struct AppChatStatusBadge: View {
    let state: AppChatStatus.State
    @State private var spin = false

    var body: some View {
        Group {
            switch state {
            case .running:
                Circle().trim(from: 0, to: 0.7)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    .frame(width: 8, height: 8)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spin)
                    .onAppear { spin = true }
            case .replied: Circle().fill(Color.blue).frame(width: 7, height: 7)
            case .failed: Circle().fill(Color.red).frame(width: 7, height: 7)
            }
        }
        .allowsHitTesting(false)
    }
}


/// What the launcher is dragging.
enum LauncherDrag: Equatable {
    case app(UUID)
    case group(UUID)
}

/// Dropping a dragged app on another app puts it in front of that app (inner order, also across sections).
/// Core apps are neither a target nor draggable.
private struct LauncherAppReorderDrop: ViewModifier {
    let enabled: Bool
    @Binding var drag: LauncherDrag?
    let reorder: (UUID) -> Void
    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content.onDrop(of: [.plainText], isTargeted: nil) { _ in
                defer { drag = nil }
                guard case .app(let id)? = drag else { return false }
                reorder(id)
                return true
            }
        } else {
            content
        }
    }
}

/// Core apps cannot be dragged; every other app can be dropped on a group.
private struct LauncherAppDrag: ViewModifier {
    let app: MiniAppDefinition
    let begin: () -> Void
    @ViewBuilder func body(content: Content) -> some View {
        if app.isCoreApp {
            content.help("Core app: always stays here")
        } else {
            content.onDrag {
                begin()
                return NSItemProvider(object: app.id.uuidString as NSString)
            }
        }
    }
}
