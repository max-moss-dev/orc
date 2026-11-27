import ApplicationServices
import CoreImage
import SwiftUI
import UniformTypeIdentifiers

/// The black shape around the notch. Closed with an activity, it widens into two ears beside the camera (icon left,
/// short value right); on hover it opens downwards into the app's island page or its native card.
struct IslandView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var service: IslandService

    private var geometry: IslandGeometry { service.geometry }
    private var phase: IslandService.Phase { service.phase(in: store) }
    private var size: CGSize { service.size(in: store) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var page: IslandService.Page { service.displayedPage(in: store) }
    /// The closed island's ears may differ in width, which moves its centre off the notch's.
    private var shift: CGFloat { service.centerShift(in: store) }
    private var radius: CGFloat { IslandService.radius(for: phase) }
    /// The shoulders into the menu bar widen as the island grows, so the top morphs with the body.
    private var shoulder: CGFloat {
        if phase == .helipad { return 6 + (IslandGeometry.flare - 6) * padReach }
        return phase == .open || phase == .banner ? IslandGeometry.flare : phase == .preview ? 9 : phase == .idle ? 0 : 6
    }
    /// How far the landing pad is out (0 to 1), for its glow and shoulders.
    private var padReach: CGFloat {
        guard phase == .helipad, let pad = service.helipad else { return 0 }
        return pad.stage == .approaching ? pad.proximity : 1
    }
    private var showsHandle: Bool { phase == .idle && service.showsIdleHandle(in: store) }
    private var hidden: Bool { phase == .idle && !geometry.hasNotch && !showsHandle }
    private var lifted: Bool { phase == .open || phase == .banner || padReach > 0.5 }
    /// The animation for a change is the one for where it is going: open and the announcement spring out with a bounce,
    /// settling into the closed island is gentle, going away is fast.
    private var motion: Animation {
        switch phase {
        case .open, .banner: IslandMotion.open
        // Follows the pointer: soft enough to feel like it reaches for the file, quick enough not to lag behind.
        case .helipad: IslandMotion.helipad
        case .preview: IslandMotion.preview
        case .compact, .hud: IslandMotion.state
        case .idle: IslandMotion.close
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Always there: going away it shrinks back into the camera notch (where black on black hides it) instead
            // of fading; without a notch it shrinks to a point at the top centre.
            IslandShape(radius: radius, flare: IslandGeometry.flare, shoulder: shoulder, minimum: geometry.hasNotch ? geometry.notch : .zero)
                    .fill(.black)
                    .frame(width: size.width + IslandGeometry.flare * 2, height: size.height)
                    // Lamplight: open, the black warms into a faint ember toward the bottom edge. The top stays pure
                    // black so it still melts into the camera notch.
                    .overlay {
                        IslandShape(radius: radius, flare: IslandGeometry.flare, shoulder: shoulder,
                                    minimum: geometry.hasNotch ? geometry.notch : .zero)
                            .fill(LinearGradient(stops: [.init(color: .clear, location: 0.45),
                                                         .init(color: IslandLamp.ember.opacity(0.55), location: 1)],
                                                 startPoint: .top, endPoint: .bottom))
                            .opacity(phase == .open ? 1 : 0)
                            .allowsHitTesting(false)
                    }
                    .scaleEffect(x: hidden ? 0.2 : 1, y: hidden ? 0.1 : 1, anchor: .top)
                    // Open, the island floats a little over what is below it, with a soft warm halo like a lamp's.
                    .shadow(color: .black.opacity(lifted ? 0.45 : 0), radius: lifted ? 14 : 0, y: lifted ? 6 : 0)
                    .shadow(color: IslandLamp.glow.opacity(phase == .open ? 0.09 : 0), radius: 26, y: 10)
                    // A carried file warms the pad: a soft glow that grows as it comes closer, brightest when armed.
                    .shadow(color: IslandMediaStyle.accent.opacity(padGlow), radius: 10 + 14 * padReach, y: 4)
                    .offset(x: shift)
                    .opacity(hidden ? 0 : 1)
            VStack(spacing: 0) {
                topStrip.frame(width: size.width, height: min(size.height, geometry.notch.height))
                ZStack(alignment: .top) {
                    VStack(spacing: 0) {
                        if let session = service.openSessionBanner {
                            IslandBanner(activity: session, app: nil) {
                                guard let destination = session.content.sessionDestination else { return }
                                service.openAgentSession(destination, store: store)
                            }
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(IslandLamp.warm.opacity(0.10)))
                            .padding(.horizontal, 14)
                            .transition(OrcMotion.arrive)
                        }
                        carousel
                    }
                    if service.showingSettings && phase == .open {
                        ScrollView {
                            IslandSettingsView(store: store, service: service)
                        }
                        .transition(.opacity)
                    }
                    if phase == .helipad, let pad = service.helipad {
                        IslandHelipadView(helipad: pad)
                            .frame(height: contentHeight)
                            .transition(.opacity)
                    } else if phase == .preview, let shown = service.compactActivity {
                        IslandPreviewLine(activity: shown, app: store.allMiniApps.first { $0.id == shown.appID })
                            .transition(OrcMotion.arrive)
                            .contentShape(Rectangle())
                            .onTapGesture { openPanel(for: shown) }
                    } else if phase == .banner, let shown = service.announcedActivity {
                        IslandBanner(activity: shown, app: store.miniApp(with: shown.appID))
                            .id(shown.id)
                            .transition(OrcMotion.arrive)
                            .contentShape(Rectangle())
                            .onTapGesture { openPanel(for: shown) }
                    }
                }
                .frame(width: size.width, height: contentHeight, alignment: .top)
                .clipped()
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(IslandShape(radius: radius))
            .offset(x: shift)
        }
        .frame(width: IslandGeometry.windowWidth, height: geometry.windowFrame.height, alignment: .top)
        .environment(\.colorScheme, .dark)
        // The animation for a change is the one for where it is going: open springs out with a bounce, closing settles fast.
        .animation(motion, value: phase)
        .animation(phase == .open ? IslandMotion.launcherReveal : motion, value: size)
        .transaction { if reduceMotion { $0.animation = nil; $0.disablesAnimations = true } }
    }

    private var contentHeight: CGFloat {
        max(0, size.height - geometry.notch.height)
    }

    private var padGlow: Double {
        guard phase == .helipad, let pad = service.helipad else { return 0 }
        if pad.stage != .approaching { return 0.5 }
        return pad.armed ? 0.6 : 0.35 * pad.proximity
    }

    /// The row level with the camera, reserved for compact activity and system HUDs.
    @ViewBuilder private var topStrip: some View {
        Group {
            if phase == .open {
                navigation.transition(.opacity)
            } else if showsHandle {
                Capsule().fill(IslandLamp.warm.opacity(0.42)).frame(width: 20, height: 2)
                    .accessibilityLabel("Open Orc notch")
            } else if phase == .hud, let hud = service.hud { hudRow(hud) }
            else if phase == .compact || phase == .preview, let first = service.compactActivity { compactRow(first) } else { Color.clear }
        }
        .modifier(IslandStripTaps(behindContent: phase == .open,
                                  single: { openPanel(for: service.announcedActivity ?? service.compactActivity) }))
        .contextMenu {
            if let id = (phase == .open ? page.appID : service.compactActivity?.appID) {
                IslandAppContextMenu(appID: id, store: store)
                Divider()
            }
            Button { OrcSettings.open(.island) } label: { Label("Island settings…", systemImage: "gearshape") }
        }
    }

    private func openPanel(for activity: IslandService.Activity?) {
        withAnimation(IslandMotion.open) { service.openFromActivity(activity, store: store) }
    }

    private var navigation: some View {
        let settings = service.showingSettings
        let id = settings ? nil : page.appID
        let app = id.flatMap { store.miniApp(with: $0) }
        let agentPage = page == .sessions || service.isTokenUsagePage(page, in: store)
        let title = settings ? "Settings" : agentPage ? "Agents & Tokens" : app?.name ?? (page == .launcher ? "Apps" : "Activity")
        return HStack(spacing: 0) {
            HStack(spacing: 2) {
                if settings || page != .overview {
                    IslandHeaderButton(title: "Back", icon: "chevron.left") {
                        if settings {
                            withAnimation(IslandMotion.swipe) { service.showingSettings = false }
                        } else {
                            go(agentPage ? .launcher : page == .launcher ? .overview : service.appBackPage)
                        }
                    }
                }
                Text(title)
                    .font(IslandLamp.title(12))
                    .foregroundStyle(IslandLamp.cream.opacity(0.82))
                    .lineLimit(1)
                    .help(title)
                    .accessibilityAddTraits(.isHeader)
                if page == .overview, !settings, !service.waiting.isEmpty {
                    Circle()
                        .fill(Color(islandHex: service.waiting.first?.content.displayTint) ?? IslandLamp.cream)
                        .frame(width: 5, height: 5)
                        .padding(.leading, 4)
                        .accessibilityLabel("\(service.waiting.count) need attention")
                }
            }
            .padding(.leading, 14)
            .frame(maxWidth: .infinity, alignment: .leading)

            Color.clear.frame(width: geometry.notch.width).allowsHitTesting(false)

            HStack(spacing: 0) {
                if let id {
                    IslandHeaderButton(title: "Open in Orc", icon: "arrow.up.right") {
                        IslandController.shared.close(store: store)
                        service.openApp(id, store: store)
                    }
                }
                if page != .launcher, !settings {
                    IslandHeaderButton(title: "Browse apps", icon: "square.grid.2x2") { go(.launcher) }
                }
                IslandHeaderButton(title: service.pinned ? "Unpin panel" : "Pin panel",
                                   icon: service.pinned ? "pin.fill" : "pin", selected: service.pinned) {
                    withAnimation(IslandMotion.swipe) { service.setPinned(!service.pinned, store: store) }
                }
                IslandHeaderButton(title: settings ? "Close settings" : "Notch settings",
                                   icon: settings ? "xmark" : "gearshape") {
                    withAnimation(IslandMotion.swipe) { service.showingSettings.toggle() }
                }
            }
            .padding(.trailing, 11)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func go(_ page: IslandService.Page) {
        withAnimation(IslandMotion.swipe) {
            service.showingSettings = false
            service.select(page, store: store)
        }
    }

    /// Closed: one activity, its mark left of the camera and its value right of it. Each ear is only as wide as what it holds.
    private func compactRow(_ shown: IslandService.Activity) -> some View {
        // The preview keeps the row, with both ears as wide as the wider one (the island stays centred on the notch).
        let ears = phase == .preview ? { let ear = service.previewEar(in: store); return (left: ear, right: ear) }() : service.compactEars(in: store)
        return IslandCompactFace(activity: shown, app: store.miniApp(with: shown.appID), notch: geometry.notch, ears: ears)
            .id(shown.id)
            .transition(IslandMotion.ears)
    }

    /// A system change in the notch row itself, like the macOS overlay moved into the notch: symbol and name left of
    /// the camera, a slim level bar (or the value) right of it.
    private func hudRow(_ hud: IslandHUD) -> some View {
        let ear = service.hudEar
        return HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: hud.icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(IslandLamp.cream)
                    .frame(width: 18).compatSymbolReplace()
                Text(hud.label).font(.system(size: 12, weight: .semibold)).foregroundStyle(IslandLamp.cream).lineLimit(1).fixedSize()
            }
            .padding(.leading, IslandGeometry.earPadding)
            .frame(width: ear, alignment: .leading)
            Color.clear.frame(width: geometry.notch.width)
            Group {
                if let level = hud.level {
                    ZStack(alignment: .leading) {
                        Capsule().fill(IslandLamp.warm.opacity(0.2))
                        Capsule().fill(IslandLamp.cream).frame(width: max(5, IslandGeometry.hudBar * level))
                    }
                    .frame(width: IslandGeometry.hudBar, height: 5)
                    .animation(OrcMotion.snappy, value: level)
                } else {
                    Text(hud.text).font(.system(size: 12, weight: .semibold)).foregroundStyle(IslandLamp.cream.opacity(0.8)).lineLimit(1).fixedSize()
                }
            }
            .padding(.trailing, IslandGeometry.earPadding)
            .frame(width: ear, alignment: .trailing)
        }
        .id(hud.kind)
        .transition(IslandMotion.ears)
    }

    /// Every island app's content (its page, or the native card) sits in one row; a swipe slides the row so the shown app
    /// leaves one way while the next comes in from the other. Opening the island lowers all of it the same short way.
    /// Pages stay loaded while the island is on, so they can keep the closed island up to date.
    private var carousel: some View {
        // Activity, Apps and the selected mini-app are ordered left to right.
        let pages = service.pages(in: store)
        let shownIndex = pages.firstIndex { $0 == page } ?? 0
        let width = geometry.expandedWidth
        let open = phase == .open
        // One slot per island app for as long as the app is in the island, whether it runs something or not: an island
        // page must not reload when its app starts or stops (a reload ends its status, which would hide it again).
        // Slots not among the pages stay loaded out of sight, so their pages can start a status by themselves.
        let slots: [IslandService.Page] = [.overview] + service.islandApps(in: store).map { .app($0.id) } + [.launcher, .sessions]
        return ZStack(alignment: .top) {
            ForEach(slots, id: \.self) { item in
                let index = pages.firstIndex(of: item)
                let visible = open && !service.showingSettings && index == shownIndex
                let offset = max(-1, min(1, (index ?? shownIndex) - shownIndex))
                let isLauncher = item == .launcher
                let horizontalOffset = isLauncher || page == .launcher ? 0 : CGFloat(offset) * width + service.dragOffset
                let verticalOffset = isLauncher ? (visible ? 0 : -14) : open ? 0 : -IslandMotion.appearOffset
                let scale = isLauncher ? (visible ? 1 : 0.985) : open ? 1 : 0.9
                let blur = isLauncher ? 0 : open ? min(abs(service.dragOffset) / 10, 4) : 10
                slot(for: item, visible: visible)
                    .frame(width: width)
                    .offset(x: horizontalOffset, y: verticalOffset)
                    .scaleEffect(scale, anchor: .top)
                    .blur(radius: blur)
                    .opacity(visible ? 1 : 0)
                    .animation(isLauncher ? IslandMotion.launcherReveal : nil, value: visible)
                    .animation(isLauncher ? nil : open ? IslandMotion.contentIn : IslandMotion.contentOut, value: open)
                    .allowsHitTesting(visible)
                    .accessibilityHidden(!visible)
            }
        }
        .frame(width: width, alignment: .top)
        .animation(IslandMotion.swipe, value: shownIndex)
        .frame(width: size.width,
               height: max(0, contentHeight - (service.openSessionBanner == nil ? 0 : IslandGeometry.bannerHeight)),
               alignment: .top)
        .clipped()
    }

    @ViewBuilder private func slot(for item: IslandService.Page, visible: Bool) -> some View {
        if item == .overview {
            IslandOverview(service: service, store: store, shown: visible)
        } else if item == .sessions {
            VStack(spacing: 0) {
                agentTabs(showingTokens: false)
                IslandOverview(service: service, store: store, shown: visible, sessionsOnly: true)
            }
        } else if item == .launcher {
            IslandLauncher(service: service, store: store)
        } else if let app = item.appID.flatMap({ id in store.allMiniApps.first { $0.id == id } }) {
            if app.runtimeID == CoreMiniApps.mediaID {
                // Native, not a web page: dragging the real file out with a card under the pointer needs AppKit.
                IslandMediaShelf(app: app, service: service, store: store, visible: visible)
            } else if app.runtimeID == "token-usage" {
                if visible {
                    VStack(spacing: 0) {
                        agentTabs(showingTokens: true)
                        appSlot(for: app, visible: true)
                    }
                }
            } else {
                appSlot(for: app, visible: visible)
            }
        }
    }

    @ViewBuilder private func agentTabs(showingTokens: Bool) -> some View {
        if let tokens = service.tokenUsageApp(in: store) {
            HStack(spacing: 6) {
                agentTab("Sessions", icon: "terminal.fill", selected: !showingTokens) { go(.sessions) }
                agentTab("Token usage", icon: "chart.bar.xaxis", selected: showingTokens) { go(.app(tokens.id)) }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: IslandGeometry.agentTabsHeight)
        }
    }

    private func agentTab(_ title: String, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(IslandLamp.cream.opacity(selected ? 1 : 0.62))
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(Capsule().fill(IslandLamp.warm.opacity(selected ? 0.15 : 0.05)))
                .overlay(Capsule().strokeBorder(IslandLamp.warm.opacity(selected ? 0.12 : 0), lineWidth: 0.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func appSlot(for app: MiniAppDefinition, visible: Bool) -> some View {
        if app.runtimeWebManifest?.entry(for: .island) != nil {
            RuntimeWebAppHostView(store: store, miniApp: app, isActive: visible, surface: .island)
                .frame(width: geometry.expandedWidth - IslandGeometry.webPageInset * 2,
                       height: service.webPageHeight(for: app.id))
                .padding(.horizontal, IslandGeometry.webPageInset)
                .padding(.vertical, IslandGeometry.webPageVerticalInset)
        } else {
            NativeIslandCard(app: app, content: service.activity(for: app.id)?.content, service: service, store: store)
        }
    }
}

private struct IslandHeaderButton: View {
    let title: String
    let icon: String
    var selected = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(selected ? IslandLamp.glow : IslandLamp.cream.opacity(hovering ? 1 : 0.62))
                .frame(width: 24, height: 24)
                .background(Circle().fill(IslandLamp.warm.opacity(hovering ? 0.13 : selected ? 0.09 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(IslandLamp.hover, value: hovering)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Native content for an island app without a page of its own: what it last sent with `orc.island.update`.
private struct NativeIslandCard: View {
    let app: MiniAppDefinition
    let content: IslandContent?
    @ObservedObject var service: IslandService
    @ObservedObject var store: AppStore

    var body: some View {
        if let content, content.style == .media { mediaBody(content) } else { statusBody }
    }

    /// Playback, after a system player: big cover, title and artist, a thin progress line and icon-only controls.
    private func mediaBody(_ content: IslandContent) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                if let image = content.image {
                    IslandArtwork(source: image, size: IslandGeometry.mediaArtwork, radius: 12)
                } else {
                    Image(systemName: content.displayIcon ?? "music.note")
                        .font(.system(size: 22, weight: .semibold)).foregroundStyle(IslandLamp.cream.opacity(0.7))
                        .frame(width: IslandGeometry.mediaArtwork, height: IslandGeometry.mediaArtwork)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(IslandLamp.warm.opacity(0.08)))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(content.title.isEmpty ? app.name : content.title)
                        .font(IslandLamp.title(14)).foregroundStyle(IslandLamp.cream).lineLimit(1)
                    if let subtitle = content.subtitle {
                        Text(subtitle).font(.system(size: 12, weight: .medium)).foregroundStyle(IslandLamp.cream.opacity(0.55)).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                IslandEqualizer(playing: content.playing ?? true, tint: IslandArtworkStore.shared.tint(for: content))
            }
            .contentShape(Rectangle())
            .onTapGesture { service.openApp(app.id, store: store) }
            if let progress = content.progress {
                HStack(spacing: 10) {
                    if let duration = content.duration {
                        Text(IslandContent.clock(progress * duration, roundingUp: false)).frame(minWidth: 30, alignment: .leading)
                    }
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(IslandLamp.warm.opacity(0.14))
                            Capsule().fill(IslandLamp.warm.opacity(0.85)).frame(width: max(3, proxy.size.width * progress))
                        }
                    }
                    .frame(height: 4)
                    .animation(.linear(duration: 1), value: progress)
                    if let duration = content.duration {
                        Text("-" + IslandContent.clock((1 - progress) * duration)).frame(minWidth: 34, alignment: .trailing)
                    }
                }
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(IslandLamp.cream.opacity(0.55))
                .frame(height: 14)
            }
            HStack(spacing: 18) {
                ForEach(Array(content.actions.enumerated()), id: \.element.id) { index, action in
                    IslandTransportButton(action: action, prominent: content.actions.count == 3 && index == 1) {
                        service.sendAction(action, to: app.id, key: service.activity(for: app.id)?.key ?? "main", store: store)
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 10)
    }

    private var statusBody: some View {
        let tint = Color(islandHex: content?.displayTint) ?? IslandLamp.cream
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if let image = content?.image {
                    IslandArtwork(source: image, size: 38, radius: 10)
                } else {
                    Image(systemName: content?.displayIcon ?? (app.icon.isEmpty ? "app.dashed" : app.icon))
                        .font(.system(size: 20, weight: .semibold)).foregroundStyle(tint)
                        .frame(width: 38, height: 38)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(IslandLamp.warm.opacity(0.08)))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(content?.title.isEmpty == false ? content!.title : app.name)
                        .font(IslandLamp.title(14)).foregroundStyle(IslandLamp.cream).lineLimit(1)
                    if let subtitle = content?.subtitle {
                        Text(subtitle).font(.system(size: 12)).foregroundStyle(IslandLamp.cream.opacity(0.6)).lineLimit(1)
                    } else if content == nil {
                        Text("Nothing running").font(.system(size: 12)).foregroundStyle(IslandLamp.cream.opacity(0.45))
                    }
                }
                Spacer(minLength: 8)
                if let content {
                    IslandLiveText(content: content) { text in
                        Text(text).font(IslandLamp.title(18).monospacedDigit()).foregroundStyle(IslandLamp.cream)
                    }
                }
            }
            if let progress = content?.progress {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(IslandLamp.warm.opacity(0.12))
                        Capsule().fill(tint).frame(width: proxy.size.width * progress)
                    }
                }
                .frame(height: 4)
            }
            if let actions = content?.actions, !actions.isEmpty {
                HStack(spacing: 8) {
                    ForEach(actions, id: \.id) { action in
                        Button { service.sendAction(action, to: app.id, key: service.activity(for: app.id)?.key ?? "main", store: store) } label: {
                            Label(action.title, systemImage: action.icon ?? "")
                                .labelStyle(IslandActionLabelStyle(hasIcon: action.icon != nil))
                                .font(.system(size: 12, weight: .medium))
                                .padding(.horizontal, 12).frame(height: 26)
                                .background(Capsule().fill(IslandLamp.warm.opacity(0.12)))
                                .foregroundStyle(IslandLamp.cream)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 12)
        .contentShape(Rectangle())
        .onTapGesture {
            FloatingPanelController.shared.show(store: store)
            store.requestedMiniAppID = app.id
        }
        .contextMenu { IslandAppContextMenu(appID: app.id, store: store) }
    }
}

/// Everything active on one screen: what waits for the user, then what runs, each as one row with its controls, so
/// nothing needs a swipe. A row opens its app's page. The island is not a launcher: only active things show.
private struct IslandOverview: View {
    @ObservedObject var service: IslandService
    @ObservedObject var store: AppStore
    var shown = true
    var sessionsOnly = false

    var body: some View {
        let rows = sessionsOnly ? service.sessionActivities : service.overviewActivities
        if rows.isEmpty, sessionsOnly {
            IslandEmptyState(icon: "terminal", title: "No agent sessions", action: "Connect agents") {
                withAnimation(IslandMotion.swipe) { service.showingSettings = true }
            }
            .modifier(IslandMotion.Stagger(index: 0, shown: shown))
        } else if rows.isEmpty {
            IslandEmptyState(icon: "moon.stars", title: "All quiet", action: "Browse apps") {
                withAnimation(IslandMotion.swipe) { service.select(.launcher, store: store) }
            }
            .modifier(IslandMotion.Stagger(index: 0, shown: shown))
        } else {
            let apps = sessionsOnly ? [] : service.activeMiniApps(in: store)
            let showAgentSessions = !sessionsOnly && service.hasRunningAgentSessions
            let showStrip = showAgentSessions || !apps.isEmpty
            let height = IslandGeometry.overviewHeight(service.rowContents(rows))
                + (showStrip ? IslandGeometry.activeAppsStripHeight : 0)
            VStack(spacing: 0) {
                if showStrip { activeAppsStrip(apps, showAgentSessions: showAgentSessions) }
                let tabsHeight = sessionsOnly && service.tokenUsageApp(in: store) != nil ? IslandGeometry.agentTabsHeight : 0
                if height > service.geometry.availablePageHeight - tabsHeight {
                    ScrollView { activityList(rows) }
                } else {
                    activityList(rows)
                }
            }
        }
    }

    private func activeAppsStrip(_ apps: [MiniAppDefinition], showAgentSessions: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if showAgentSessions {
                    activeAppChip("Agents & Tokens", icon: "terminal.fill") {
                        service.select(.sessions, store: store)
                    }
                }
                ForEach(apps, id: \.id) { app in
                    activeAppChip(app.name, icon: app.icon.isEmpty ? "app.dashed" : app.icon) {
                        service.launch(app.id, store: store)
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .frame(height: IslandGeometry.activeAppsStripHeight)
        .accessibilityLabel("Active apps")
    }

    private func activeAppChip(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(IslandMotion.swipe) { action() }
        } label: {
            IslandChipLabel(title: title, icon: icon)
        }
        .buttonStyle(.plain)
        .help("Open \(title)")
    }

    private func activityList(_ rows: [IslandService.Activity]) -> some View {
        VStack(alignment: .leading, spacing: IslandGeometry.overviewSpacing) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, activity in
                IslandActivityRow(activity: activity, app: store.miniApp(with: activity.appID), service: service,
                                  store: store, prominent: index == 0)
                    .overlay(alignment: .bottom) {
                        // A hairline that starts under the text, not the icon, so the icons read as one column.
                        if index < rows.count - 1 {
                            Rectangle().fill(IslandLamp.warm.opacity(0.07)).frame(height: 0.5)
                                .padding(.leading, 44)
                                .offset(y: IslandGeometry.overviewSpacing / 2)
                                .allowsHitTesting(false)
                        }
                    }
                    .modifier(IslandMotion.Stagger(index: index, shown: shown))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, IslandGeometry.overviewPadding)
        .animation(OrcMotion.snappy, value: rows.map(\.id))
    }
}

/// Nothing to show: a small lamp-lit mark, a calm title and the one action that fills the space.
private struct IslandEmptyState: View {
    let icon: String
    let title: String
    let action: String
    let perform: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(IslandLamp.glow)
                .frame(width: 26, height: 26)
                .background(Circle().fill(RadialGradient(colors: [IslandLamp.glow.opacity(0.22), IslandLamp.glow.opacity(0.06)],
                                                         center: .center, startRadius: 0, endRadius: 13)))
                .accessibilityHidden(true)
            Text(title)
                .font(IslandLamp.title(13, .medium)).foregroundStyle(IslandLamp.cream.opacity(0.7))
                .lineLimit(1)
            Spacer(minLength: 8)
            Button(action: perform) {
                HStack(spacing: 4) {
                    Text(action)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(IslandLamp.cream.opacity(hovering ? 1 : 0.85))
                .padding(.horizontal, 11)
                .frame(height: 24)
                .background(Capsule().fill(IslandLamp.warm.opacity(hovering ? 0.16 : 0.09)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .animation(IslandLamp.hover, value: hovering)
        }
        .padding(.horizontal, 16)
        .frame(height: IslandGeometry.emptyHeight)
    }
}

/// A pill naming an app in the overview's strip: its symbol in the lamp colour, the name in cream.
private struct IslandChipLabel: View {
    let title: String
    let icon: String
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(IslandLamp.glow.opacity(0.9))
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(IslandLamp.cream.opacity(hovering ? 1 : 0.86))
        }
        .lineLimit(1)
        .padding(.horizontal, 11)
        .frame(height: 28)
        .background(Capsule().fill(IslandLamp.warm.opacity(hovering ? 0.14 : 0.08)))
        .overlay(Capsule().strokeBorder(IslandLamp.warm.opacity(0.08), lineWidth: 0.5))
        .contentShape(Capsule())
        .onHover { hovering = $0 }
        .animation(IslandLamp.hover, value: hovering)
    }
}

private struct IslandLauncher: View {
    @ObservedObject var service: IslandService
    @ObservedObject var store: AppStore

    var body: some View {
        let apps = service.launcherApps(in: store)
        if IslandGeometry.unclampedLauncherHeight(apps.count + 1) > service.geometry.availablePageHeight {
            ScrollView { appGrid(apps) }
        } else {
            appGrid(apps)
        }
    }

    private func appGrid(_ apps: [MiniAppDefinition]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: IslandGeometry.launcherColumns), spacing: 6) {
            IslandLauncherTile(name: "Agents & Tokens", icon: "terminal.fill",
                               running: service.hasRunningAgentSessions) {
                withAnimation(IslandMotion.swipe) { service.select(.sessions, store: store) }
            }
            ForEach(apps, id: \.id) { app in
                IslandLauncherTile(name: app.name, icon: app.icon, running: service.activity(for: app.id) != nil,
                                   tracked: service.isTracked(app.id, in: store)) {
                    withAnimation(IslandMotion.swipe) { service.launch(app.id, store: store) }
                }
                .contextMenu { IslandAppContextMenu(appID: app.id, store: store) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }
}

private struct IslandLauncherTile: View {
    let name: String
    let icon: String
    let running: Bool
    var tracked = false
    let perform: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: perform) {
            VStack(spacing: 6) {
                Image(systemName: icon.isEmpty ? "app.dashed" : icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(hovering ? IslandLamp.glow : IslandLamp.cream.opacity(0.9))
                    .frame(width: 26, height: 26)
                    .overlay(alignment: .bottomTrailing) {
                        if running {
                            Circle().fill(Color(red: 0.5, green: 0.86, blue: 0.56)).frame(width: 7, height: 7)
                                .overlay(Circle().stroke(Color.black, lineWidth: 1.5))
                                .offset(x: 2, y: 1)
                        }
                    }

                HStack(spacing: 3) {
                    if tracked { Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(IslandLamp.glow.opacity(0.85)) }
                    Text(name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                }
                .foregroundStyle(IslandLamp.cream.opacity(hovering ? 0.95 : 0.74))
            }
            .frame(maxWidth: .infinity, minHeight: IslandGeometry.launcherTile)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(IslandLamp.warm.opacity(hovering ? 0.09 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help("Open \(name)")
        .accessibilityValue(running ? "Running" : tracked ? "Kept in notch" : "")
        .onHover { hovering = $0 }
        .animation(IslandLamp.hover, value: hovering)
    }
}

/// One activity on the overview: cover or icon, title and subtitle, live time or equalizer, the app's buttons as icons,
/// and for something waiting an orange mark and a close button. A thin line under it shows progress.
private struct IslandActivityRow: View {
    let activity: IslandService.Activity
    let app: MiniAppDefinition?
    @ObservedObject var service: IslandService
    @ObservedObject var store: AppStore
    var prominent = false
    @State private var hovering = false

    var body: some View {
        Group {
            if activity.content.alarm { alarmBody } else { rowBody }
        }
        .padding(.horizontal, 2)
    }

    /// An alarm or a question is never cut short: full title and text, and buttons that say what they do.
    private var alarmBody: some View {
        let content = activity.content
        let tint = Color(islandHex: content.displayTint) ?? IslandLamp.cream
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                leading(content, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(content.title.isEmpty ? app?.name ?? "" : content.title)
                        .font(IslandLamp.title(14)).foregroundStyle(IslandLamp.cream)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text(content.subtitle ?? app?.name ?? "")
                        .font(.system(size: 11.5)).foregroundStyle(IslandLamp.cream.opacity(0.6))
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                IslandLiveText(content: content) { text in
                    Text(text).font(.system(size: 13, weight: .bold).monospacedDigit()).foregroundStyle(tint).lineLimit(1).fixedSize()
                }
            }
            HStack(spacing: 6) {
                ForEach(Array(content.actions.enumerated()), id: \.element.id) { index, action in
                    IslandAlarmButton(icon: action.icon, title: action.title, primary: index == 0, tint: tint) {
                        service.sendAction(action, to: activity.appID, key: activity.key, store: store)
                    }
                }
                Spacer(minLength: 0)
                IslandRowButton(icon: "xmark", title: "Dismiss", small: true) {
                    withAnimation(OrcMotion.snappy) { service.dismiss(activity) }
                }
            }
        }
        .frame(height: IslandGeometry.alarmRow, alignment: .top)
        .padding(.top, 4)
    }

    private var rowBody: some View {
        let content = activity.content
        let tint = Color(islandHex: content.displayTint) ?? IslandLamp.cream
        let usage = service.tokenUsageLabel(for: activity)
        let detail = [usage, content.subtitle ?? app?.name].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                leading(content, tint: tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text(content.title.isEmpty ? app?.name ?? "" : content.title)
                        .font(prominent ? IslandLamp.title(16) : .system(size: 12.5, weight: .semibold))
                        .foregroundStyle(IslandLamp.cream).lineLimit(1)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 11)).foregroundStyle(IslandLamp.cream.opacity(0.55)).lineLimit(1)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 4)
                if content.style == .media {
                    IslandEqualizer(playing: content.playing ?? true, tint: IslandArtworkStore.shared.tint(for: content))
                } else {
                    IslandLiveText(content: content) { text in
                        Text(text)
                            .font(IslandLamp.title(prominent ? 16 : 12.5, .medium)).monospacedDigit()
                            .foregroundStyle(activity.waits ? tint : IslandLamp.cream.opacity(0.86))
                            .lineLimit(1).fixedSize()
                    }
                }
                HStack(spacing: 2) {
                    ForEach(content.actions, id: \.id) { action in
                        IslandRowButton(icon: action.icon, title: action.title) {
                            service.sendAction(action, to: activity.appID, key: activity.key, store: store)
                        }
                    }
                    if activity.waits {
                        IslandRowButton(icon: "xmark", title: "Dismiss", small: true) {
                            withAnimation(OrcMotion.snappy) { service.dismiss(activity) }
                        }
                    }
                }
            }
            .frame(height: prominent ? IslandGeometry.leadRow : IslandGeometry.overviewRow)
            .contentShape(Rectangle())
            .onTapGesture {
                if content.fullText != nil {
                    withAnimation(IslandMotion.swipe) { service.expandedID = service.expandedID == activity.id ? nil : activity.id }
                } else if content.sessionDestination != nil {
                    withAnimation(IslandMotion.swipe) { service.select(.sessions, store: store) }
                } else {
                    service.focus(activity.appID, explicit: true)
                    withAnimation(IslandMotion.swipe) { service.launch(activity.appID, activityKey: activity.key, store: store) }
                }
            }
            if service.expandedID == activity.id, content.fullText != nil {
                IslandInlineReply(content: content, extra: IslandGeometry.replyExtra(options: !content.replyOptions.isEmpty)) {
                    withAnimation(IslandMotion.swipe) { service.expandedID = nil }
                }
                .transition(.opacity)
            }
            if let progress = content.progress {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(IslandLamp.warm.opacity(0.12))
                        Capsule().fill(content.style == .media ? IslandLamp.warm.opacity(0.8) : tint).frame(width: max(2, proxy.size.width * progress))
                    }
                }
                .frame(height: 2)
                .padding(.leading, prominent ? 50 : 42)
                .padding(.bottom, IslandGeometry.overviewProgress - 2)
                .animation(.linear(duration: 1), value: progress)
            }
        }
        // A soft highlight under the pointer says the row can be clicked (it opens the app's page).
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(IslandLamp.warm.opacity(hovering ? 0.07 : 0)).padding(.horizontal, -8))
        .contentShape(Rectangle())
        .contextMenu {
            if !activity.waits {
                Button {
                    withAnimation(OrcMotion.snappy) { service.dismiss(activity) }
                } label: {
                    Label("Hide activity", systemImage: "eye.slash")
                }
            }
        }
        .onHover { hovering = $0 }
        .animation(IslandLamp.hover, value: hovering)
    }

    @ViewBuilder private func leading(_ content: IslandContent, tint: Color) -> some View {
        let size: CGFloat = prominent && !content.alarm ? 40 : 32
        Group {
            if let image = content.image {
                IslandArtwork(source: image, size: size, radius: 8)
            } else {
                AppIconImage(name: content.displayIcon ?? (app?.icon.isEmpty == false ? app!.icon : "app.dashed"))
                    .font(.system(size: prominent && !content.alarm ? 18 : 13, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: size, height: size)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.opacity(0.11)))
            }
        }
        .overlay(alignment: .topTrailing) {
            if activity.waits && !content.alarm {
                Circle().fill(tint).frame(width: 8, height: 8)
                    .overlay(Circle().stroke(Color.black, lineWidth: 1.5)).offset(x: 3, y: -3)
            }
        }
        .overlay(alignment: .bottomTrailing) { stateBadge(content).offset(x: 4, y: 4) }
    }

    /// Working, done, waiting or idle, drawn on an agent's app icon, which has no state of its own.
    @ViewBuilder private func stateBadge(_ content: IslandContent) -> some View {
        let state: (symbol: String, color: Color)? = {
            guard content.image != nil else { return nil }
            let key = activity.key
            if key.hasPrefix("work-") || key.hasPrefix("chat-") { return ("ellipsis", Color(red: 0.95, green: 0.62, blue: 0.2)) }
            if key.hasPrefix("done-") { return ("checkmark", Color(red: 0.3, green: 0.8, blue: 0.5)) }
            if key.hasPrefix("wait-") || key.hasPrefix("ask-") { return ("hand.raised.fill", Color(red: 0.95, green: 0.8, blue: 0.25)) }
            if key.hasPrefix("idle-") { return ("moon.zzz.fill", Color.gray) }
            return nil
        }()
        if let state {
            Image(systemName: state.symbol).font(.system(size: 7.5, weight: .heavy)).foregroundStyle(.black)
                .frame(width: 15, height: 15)
                .background(Circle().fill(state.color))
                .overlay(Circle().stroke(Color.black, lineWidth: 1.5))
        }
    }
}

/// A small control in an overview row: the symbol alone, a soft circle under the pointer; the title when there is no icon.
/// A labelled button of an alarm row; the first one is filled in the alarm's colour.
private struct IslandAlarmButton: View {
    let icon: String?
    let title: String
    let primary: Bool
    let tint: Color
    let perform: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: perform) {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.system(size: 10.5, weight: .bold)) }
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(primary ? IslandLamp.ink : IslandLamp.cream)
            .padding(.horizontal, 11).frame(height: 28)
            .background(Capsule().fill(primary ? tint.opacity(hovering ? 1 : 0.9) : IslandLamp.warm.opacity(hovering ? 0.2 : 0.12)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(title)
        .onHover { hovering = $0 }
        .animation(IslandLamp.hover, value: hovering)
    }
}

private struct IslandRowButton: View {
    let icon: String?
    let title: String
    var small = false
    let perform: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: perform) {
            Group {
                if let icon {
                    Image(systemName: icon).font(.system(size: small ? 9 : 12, weight: .bold)).compatSymbolReplace()
                } else {
                    Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
                }
            }
            .foregroundStyle(IslandLamp.cream.opacity(hovering ? 1 : (small ? 0.55 : 0.8)))
            .frame(minWidth: 26, minHeight: 26)
            .padding(.horizontal, icon == nil ? 6 : 0)
            .background(Capsule().fill(IslandLamp.warm.opacity(hovering ? 0.14 : (icon == nil ? 0.08 : 0))))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(title)
        .onHover { hovering = $0 }
        .animation(IslandLamp.hover, value: hovering)
    }
}

/// A process that just started (or started waiting), announced for a few seconds below the notch: its mark, title,
/// subtitle and value, larger than the closed island shows them. Hovering opens the island as usual.
private struct IslandCompactFace: View {
    let activity: IslandService.Activity
    let app: MiniAppDefinition?
    let notch: CGSize
    let ears: (left: CGFloat, right: CGFloat)
    var frozen = false

    @ObservedObject private var artwork = IslandArtworkStore.shared

    var body: some View {
        let content = activity.content
        let tint = Color(islandHex: content.displayTint) ?? IslandLamp.cream
        HStack(spacing: 0) {
            Group {
                if let image = content.image {
                    IslandArtwork(source: image, size: IslandGeometry.compactArtwork, radius: 6)
                } else {
                    Image(systemName: content.displayIcon ?? (app?.icon.isEmpty == false ? app!.icon : "app.dashed"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 15)
                }
            }
            .padding(.leading, IslandGeometry.earPadding)
            .frame(width: ears.left, alignment: .leading)
            Color.clear.frame(width: notch.width)
            Group {
                if content.style == .media {
                    IslandEqualizer(playing: content.playing ?? true, tint: artwork.tint(for: content), frozen: frozen)
                } else {
                    HStack(spacing: IslandGeometry.chipSpacing) {
                        if let progress = content.progress {
                            IslandRing(progress: progress, tint: tint).frame(width: 14, height: 14)
                        }
                        if frozen {
                            if let text = content.trailingText(at: Date()) { timeLabel(text) }
                        } else {
                            IslandLiveText(content: content) { timeLabel($0) }
                        }
                    }
                }
            }
            .padding(.trailing, IslandGeometry.earPadding)
            .frame(width: ears.right, alignment: .trailing)
        }
        .frame(height: notch.height)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(content.title.isEmpty ? app?.name ?? "Activity" : content.title)
    }

    private func timeLabel(_ value: String) -> some View {
        Text(value).font(.system(size: 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(IslandLamp.cream).lineLimit(1).fixedSize()
    }
}

private struct IslandBanner: View {
    let activity: IslandService.Activity
    let app: MiniAppDefinition?
    var frozen = false
    var openSession: (() -> Void)? = nil

    @ObservedObject private var artwork = IslandArtworkStore.shared

    var body: some View {
        let content = activity.content
        let tint = Color(islandHex: content.displayTint) ?? artwork.tint(for: content)
        HStack(spacing: 11) {
            if let image = content.image {
                IslandArtwork(source: image, size: 36, radius: 8)
            } else {
                Image(systemName: content.displayIcon ?? (app?.icon.isEmpty == false ? app!.icon : "app.dashed"))
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(tint)
                    .frame(width: 36, height: 36)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.opacity(0.11)))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(content.title.isEmpty ? app?.name ?? "" : content.title)
                    .font(IslandLamp.title(15)).foregroundStyle(IslandLamp.cream).lineLimit(1)
                if let subtitle = content.subtitle ?? app?.name {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(IslandLamp.cream.opacity(0.61)).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if content.style == .media {
                IslandEqualizer(playing: content.playing ?? true, tint: tint, frozen: frozen)
            } else if frozen {
                if let text = content.trailingText(at: Date()) { valueLabel(text, tint: tint) }
            } else {
                IslandLiveText(content: content) { valueLabel($0, tint: tint) }
            }
            if let openSession {
                IslandRowButton(icon: "arrow.up.right.square", title: "Open Session", perform: openSession)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 7)
        .frame(height: IslandGeometry.bannerHeight)
    }

    private func valueLabel(_ text: String, tint: Color) -> some View {
        Text(text).font(.system(size: 12, weight: .bold).monospacedDigit())
            .foregroundStyle(activity.waits ? tint : IslandLamp.cream.opacity(0.86))
            .lineLimit(1).fixedSize()
    }
}

/// The preview's line under the closed island's row: the process's symbol and "title · subtitle", sliding when it is
/// longer than the island, like Alcove's now-playing line.
private struct IslandPreviewLine: View {
    let activity: IslandService.Activity
    let app: MiniAppDefinition?

    var body: some View {
        let content = activity.content
        let title = content.title.isEmpty ? app?.name ?? "" : content.title
        let text = [title, content.subtitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
        HStack(spacing: 7) {
            Image(systemName: content.style == .media ? "music.note" : (content.displayIcon ?? (app?.icon.isEmpty == false ? app!.icon : "app.dashed")))
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(IslandLamp.cream.opacity(0.6))
            IslandMarquee(text: text)
        }
        .padding(.horizontal, 16)
        .frame(height: IslandGeometry.previewLine - 4, alignment: .center)
    }
}

/// One line of text that slides back and forth when it does not fit, resting at each end.
private struct IslandMarquee: View {
    let text: String
    @State private var shift: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let natural = IslandService.textWidth(text, .systemFont(ofSize: 12, weight: .semibold))
            let label = Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(IslandLamp.cream.opacity(0.85)).lineLimit(1)
            Group {
                if !reduceMotion && natural > proxy.size.width {
                    label.fixedSize().offset(x: shift)
                        .task(id: text) { await run(distance: natural - proxy.size.width) }
                } else {
                    label
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
        }
    }

    private func run(distance: CGFloat) async {
        shift = 0
        let travel = Double(distance) / 30 + 0.3
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            withAnimation(.easeInOut(duration: travel)) { shift = -distance }
            try? await Task.sleep(nanoseconds: UInt64((travel + 1.5) * 1_000_000_000))
            withAnimation(.easeInOut(duration: travel)) { shift = 0 }
            try? await Task.sleep(nanoseconds: UInt64(travel * 1_000_000_000))
        }
    }
}

/// A player control: just the symbol, a soft circle under the pointer; the middle one (play / pause) larger.
/// An action without an icon shows its title.
private struct IslandTransportButton: View {
    let action: IslandContent.Action
    let prominent: Bool
    let perform: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: perform) {
            Group {
                if let icon = action.icon {
                    Image(systemName: icon).font(.system(size: prominent ? 22 : 16, weight: .semibold))
                        .compatSymbolReplace()
                } else {
                    Text(action.title).font(.system(size: 12, weight: .medium))
                }
            }
            .foregroundStyle(IslandLamp.cream.opacity(hovering ? 1 : 0.85))
            .frame(minWidth: prominent ? 44 : 36, minHeight: prominent ? 44 : 36)
            .padding(.horizontal, action.icon == nil ? 8 : 0)
            .background(Capsule().fill(IslandLamp.warm.opacity(hovering ? 0.12 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(action.title)
        .onHover { hovering = $0 }
        .animation(IslandLamp.hover, value: hovering)
    }
}

/// Single and double taps on the notch row. With buttons in the row (the open island: app icons, pin) the taps go on a
/// layer behind it: a double-tap gesture on the row itself makes every button wait out the double-click interval.
/// The closed island has only icons and text in the row, so the taps sit on the row and catch clicks on them too.
/// A click on the notch row opens the island at once: there is no double-click here, since a double-click gesture
/// makes every single click wait out the double-click interval first.
private struct IslandStripTaps: ViewModifier {
    let behindContent: Bool
    let single: () -> Void

    func body(content: Content) -> some View {
        if behindContent {
            content.background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: single) }
        } else {
            content.contentShape(Rectangle()).onTapGesture(perform: single)
        }
    }
}

private struct IslandActionLabelStyle: LabelStyle {
    let hasIcon: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            if hasIcon { configuration.icon }
            configuration.title
        }
    }
}

/// The trailing text, redrawn each second while it is a live time (`endsAt` / `startedAt`).
private struct IslandLiveText<Label: View>: View {
    let content: IslandContent
    @ViewBuilder let label: (String) -> Label

    var body: some View {
        if content.ticks {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if let text = content.trailingText(at: context.date) { label(text) }
            }
        } else if let text = content.trailing {
            label(text)
        }
    }
}

/// Cover art from an https URL or a data URL. Shows a dim tile while loading or when the image does not load.
private struct IslandArtwork: View {
    let source: String
    let size: CGFloat
    let radius: CGFloat

    @ObservedObject private var store = IslandArtworkStore.shared

    var body: some View {
        Group {
            if let image = store.image(for: source) {
                Image(nsImage: image).resizable().scaledToFill().transition(.opacity)
            } else {
                placeholder
            }
        }
        .animation(OrcMotion.gentle, value: store.image(for: source) != nil)
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(IslandLamp.warm.opacity(0.1))
    }
}

/// Cover art for the island, loaded once per source (https or data URL) and kept for the last few, with a colour taken
/// from each cover so a media activity's equalizer matches its art, as on a phone's lock screen.
@MainActor
final class IslandArtworkStore: ObservableObject {
    static let shared = IslandArtworkStore()

    @Published private var images: [String: NSImage] = [:]
    private var colors: [String: Color] = [:]
    private var order: [String] = []
    private var loading: Set<String> = []

    /// The image when it is in; starts loading it otherwise.
    func image(for source: String) -> NSImage? {
        if let image = images[source] { return image }
        load(source)
        return nil
    }

    /// The equalizer colour for a media activity: from its cover when loaded, else its tint, else white.
    func tint(for content: IslandContent) -> Color {
        if let source = content.image, let color = colors[source] { return color }
        if let source = content.image { load(source) }
        return Color(islandHex: content.displayTint) ?? IslandLamp.cream
    }

    private func load(_ source: String) {
        guard !loading.contains(source), images[source] == nil else { return }
        loading.insert(source)
        // Never while a view is drawing: the result is published on a later turn of the run loop.
        Task { @MainActor in
            defer { loading.remove(source) }
            let data: Data?
            if source.hasPrefix("data:"), let comma = source.firstIndex(of: ",") {
                data = Data(base64Encoded: String(source[source.index(after: comma)...]))
            } else if let url = URL(string: source), url.scheme == "https" {
                data = try? await URLSession.shared.data(from: url).0
            } else {
                data = nil
            }
            guard let data, let image = NSImage(data: data) else { return }
            colors[source] = Self.accent(of: image)
            images[source] = image
            order.append(source)
            while order.count > 24 {
                let old = order.removeFirst()
                images[old] = nil
                colors[old] = nil
            }
        }
    }

    /// The cover's average colour, made bright and clear enough to read on black.
    private static func accent(of image: NSImage) -> Color? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let input = CIImage(cgImage: cg)
        guard let filter = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: input, kCIInputExtentKey: CIVector(cgRect: input.extent)]),
              let output = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        CIContext(options: [.workingColorSpace: NSNull()]).render(output, toBitmap: &pixel, rowBytes: 4,
                                                                   bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        let color = NSColor(srgbRed: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        color.usingColorSpace(.sRGB)?.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        // A grey cover gives a soft white; a coloured one keeps its hue, lifted to stand out on black.
        let lifted = NSColor(hue: hue, saturation: saturation < 0.12 ? 0 : min(max(saturation * 1.3, 0.35), 0.8),
                             brightness: max(brightness, 0.85), alpha: 1)
        return Color(nsColor: lifted)
    }
}

/// Four bars that bounce while playing and lie low and still while paused, like a player's level meter.
/// Each bar follows its own pair of slow waves, so the movement never visibly repeats. Still with Reduce Motion.
private struct IslandEqualizer: View {
    let playing: Bool
    let tint: Color
    var frozen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Each bar's own pair of waves (speeds and offsets) and how much it moves: the middle bars reach highest, the outer
    /// ones stay lower, like a level meter around a beat.
    private static let bars: [(a: Double, b: Double, c: Double, reach: Double)] =
        [(2.3, 5.1, 0.7, 0.55), (3.4, 6.7, 1.9, 0.8), (2.9, 7.9, 3.1, 1), (3.8, 6.1, 4.4, 0.8), (2.6, 5.6, 5.3, 0.55)]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 40, paused: !playing || reduceMotion || frozen)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            // A slow swell over all the bars, so loud and quiet passages take turns.
            let swell = 0.75 + 0.25 * sin(time * 0.9)
            HStack(alignment: .center, spacing: IslandGeometry.equalizerGap) {
                ForEach(0..<Self.bars.count, id: \.self) { index in
                    Capsule()
                        .fill(LinearGradient(colors: [tint, tint.opacity(playing ? 0.55 : 0.35)], startPoint: .top, endPoint: .bottom))
                        .opacity(playing ? 1 : 0.5)
                        .frame(width: IslandGeometry.equalizerBar, height: height(index, time, swell))
                }
            }
            .frame(height: 16)
            .animation(OrcMotion.gentle, value: playing)
        }
    }

    private func height(_ index: Int, _ time: TimeInterval, _ swell: Double) -> CGFloat {
        // Paused: all bars the same short height, so it reads as a calm line rather than broken bars.
        guard playing else { return 3 }
        let bar = Self.bars[index]
        guard !reduceMotion && !frozen else { return 3 + CGFloat(bar.reach) * 9 }
        // Three waves per bar: a slow body, a quicker flutter and a sharp kick that only shows on its peaks.
        let body = sin(time * bar.a + bar.c) * 0.5 + 0.5
        let flutter = sin(time * bar.b + bar.c * 1.7) * 0.5 + 0.5
        let kick = pow(max(0, sin(time * 2.2 + bar.c * 0.9)), 6)
        let level = min(1, (body * 0.55 + flutter * 0.3 + kick * 0.45) * swell * bar.reach)
        return 3 + CGFloat(level) * 13
    }
}

private struct IslandRing: View {
    let progress: Double
    let tint: Color

    var body: some View {
        ZStack {
            Circle().stroke(IslandLamp.warm.opacity(0.18), lineWidth: 2.5)
            Circle().trim(from: 0, to: progress).stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
        }
    }
}

/// Flat top, rounded bottom corners, like the notch it grows out of. With `flare`, the top corners curve outwards into
/// the menu bar the way the notch's own shoulders do; the body is then `flare` narrower on each side than the rect.
struct IslandShape: Shape {
    var radius: CGFloat
    /// The body is this much narrower than the rect on each side, room for the shoulders.
    var flare: CGFloat = 0
    /// How far the shoulders curve out (at most `flare`); it grows with the island so the top morphs with the body.
    var shoulder: CGFloat?
    /// The body never draws smaller than this (the physical notch), so a spring settling inwards cannot uncover it.
    var minimum: CGSize = .zero

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(radius, shoulder ?? flare) }
        set { radius = newValue.first; shoulder = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        var rect = rect
        let width = max(rect.width, minimum.width + flare * 2), height = max(rect.height, minimum.height)
        rect = CGRect(x: rect.midX - width / 2, y: rect.minY, width: width, height: height)
        let left = rect.minX + flare, right = rect.maxX - flare
        let r = min(radius, rect.height / 2, (right - left) / 2)
        let f = max(0, min(shoulder ?? flare, flare, rect.height / 2))
        var path = Path()
        path.move(to: CGPoint(x: left - f, y: rect.minY))
        path.addLine(to: CGPoint(x: right + f, y: rect.minY))
        if f > 0 { path.addQuadCurve(to: CGPoint(x: right, y: rect.minY + f), control: CGPoint(x: right, y: rect.minY)) }
        path.addLine(to: CGPoint(x: right, y: rect.maxY - r))
        path.addQuadCurve(to: CGPoint(x: right - r, y: rect.maxY), control: CGPoint(x: right, y: rect.maxY))
        path.addLine(to: CGPoint(x: left + r, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: left, y: rect.maxY - r), control: CGPoint(x: left, y: rect.maxY))
        path.addLine(to: CGPoint(x: left, y: rect.minY + f))
        if f > 0 { path.addQuadCurve(to: CGPoint(x: left - f, y: rect.minY), control: CGPoint(x: left, y: rect.minY)) }
        path.closeSubpath()
        return path
    }
}

extension Color {
    init?(islandHex hex: String?) {
        guard let hex, hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}

/// What the card flying into the notch turns into on the way (`IslandFlight`): the status it lands as, drawn once into
/// an image, laid out like `IslandBanner` or the closed island's row. `top` is the card's part above the island (past
/// the screen's top edge), plain black.
struct IslandFlightFace: View {
    let activity: IslandService.Activity
    let banner: Bool
    let size: CGSize
    let notch: CGSize
    let top: CGFloat

    var body: some View {
        let app = AppStore.shared.miniApp(with: activity.appID)
        VStack(spacing: 0) {
            Color.black.frame(height: top)
            if banner {
                Color.black.frame(height: notch.height)
                IslandBanner(activity: activity, app: app, frozen: true)
            } else {
                IslandCompactFace(activity: activity, app: app, notch: notch,
                                  ears: IslandService.ears(for: activity.content), frozen: true)
            }
        }
        .frame(width: size.width, height: top + size.height, alignment: .top)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
    }
}


/// The open row of a finished agent turn: its whole reply, the answers it offered as buttons, and a field to answer
/// (text, pasted or dropped images).
private struct IslandInlineReply: View {
    let content: IslandContent
    let extra: CGFloat
    let sent: () -> Void
    @State private var draft = ""
    @State private var images: [URL] = []
    @State private var failed = false
    @State private var note: String?

    private var destination: AgentSessionDestination? { content.sessionDestination }
    private var canReply: Bool { destination?.resumeCommand != nil }
    private var canSend: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                Text(Self.markdown(content.fullText ?? ""))
                    .font(.system(size: 12.5))
                    .foregroundStyle(IslandLamp.cream.opacity(0.9))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
            }
            .mask(LinearGradient(stops: [.init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            if canReply {
                if !content.replyOptions.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(Array(content.replyOptions.enumerated()), id: \.offset) { index, option in
                            Button { send(option, withImages: false) } label: {
                                Text(option).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                    .padding(.horizontal, 12).frame(height: 30)
                                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(index == 0 ? IslandLamp.cream : IslandLamp.warm.opacity(0.14)))
                                    .foregroundStyle(index == 0 ? IslandLamp.ink : IslandLamp.cream)
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer(minLength: 0)
                    }
                }
                if !images.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(images, id: \.self) { url in
                                ZStack(alignment: .topTrailing) {
                                    if let image = NSImage(contentsOf: url) {
                                        Image(nsImage: image).resizable().scaledToFill().frame(width: 40, height: 40)
                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    }
                                    Button { images.removeAll { $0 == url } } label: {
                                        Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(IslandLamp.cream, .black.opacity(0.7))
                                    }
                                    .buttonStyle(.plain).offset(x: 5, y: -5)
                                }
                                .padding(.top, 5).padding(.trailing, 5)
                            }
                        }
                    }
                    .frame(height: 50)
                }
                HStack(spacing: 8) {
                    ZStack(alignment: .leading) {
                        if draft.isEmpty {
                            Text("Reply or paste an image…").font(.system(size: 12.5)).foregroundStyle(IslandLamp.cream.opacity(0.4)).allowsHitTesting(false)
                        }
                        IslandReplyField(text: $draft, onSubmit: { send(draft, withImages: true) }, onPasteImage: pasteImage)
                    }
                    .frame(height: 22)
                    Button { send(draft, withImages: true) } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 22))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(canSend ? IslandLamp.cream : IslandLamp.warm.opacity(0.25))
                    .disabled(!canSend)
                }
                .padding(.leading, 12).padding(.trailing, 5).frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(IslandLamp.warm.opacity(0.10)))
                .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in attach(providers); return true }
                if let note {
                    Text(note).font(.system(size: 11)).foregroundStyle(IslandLamp.cream.opacity(0.6))
                }
                if failed {
                    Text("Could not find the agent command.").font(.system(size: 11)).foregroundStyle(.red.opacity(0.9))
                }
            }
        }
        .padding(.leading, 42)
        .padding(.trailing, 2)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .frame(height: extra, alignment: .top)
    }

    /// An image on the clipboard (and no text) is attached; false leaves the paste to the text field.
    private func pasteImage() -> Bool {
        let board = NSPasteboard.general
        var added = false
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for url in urls where UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true {
                images.append(url); added = true
            }
        }
        if !added, board.string(forType: .string) == nil, let image = (board.readObjects(forClasses: [NSImage.self]) as? [NSImage])?.first,
           let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            let url = Self.folder().appendingPathComponent("\(UUID().uuidString).png")
            if (try? png.write(to: url)) != nil { images.append(url); added = true }
        }
        return added
    }

    /// Bold, italics, code and links rendered; line breaks and list dashes kept as written.
    private static func markdown(_ text: String) -> AttributedString {
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace
        guard var result = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        for run in result.runs where run.inlinePresentationIntent?.contains(.code) == true {
            result[run.range].font = .system(size: 11.5, design: .monospaced)
            result[run.range].backgroundColor = IslandLamp.warm.opacity(0.12)
        }
        return result
    }

    /// A copy in the island's own folder, so the agent can read it wherever the original sat.
    private static func copy(of url: URL) -> URL {
        let target = folder().appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        return (try? FileManager.default.copyItem(at: url, to: target)) != nil ? target : url
    }

    private static func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("orc-island-images", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Pasted or dropped images (data or files) become files the agent can read.
    private func attach(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.canLoadObject(ofClass: NSImage.self) {
                _ = provider.loadObject(ofClass: NSImage.self) { object, _ in
                    guard let image = object as? NSImage, let tiff = image.tiffRepresentation,
                          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
                    let url = Self.folder().appendingPathComponent("\(UUID().uuidString).png")
                    guard (try? png.write(to: url)) != nil else { return }
                    DispatchQueue.main.async { images.append(url) }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                    guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil),
                          UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true else { return }
                    DispatchQueue.main.async { images.append(url) }
                }
            }
        }
    }

    private func send(_ text: String, withImages: Bool) {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let attached = withImages ? images : []
        guard !typed.isEmpty || !attached.isEmpty, let destination else { return }
        var message = typed.isEmpty ? "See the attached image." : typed
        if !attached.isEmpty { message += "\n\n" + attached.map { "Image: \($0.path)" }.joined(separator: "\n") }
        switch destination.send(message) {
        case .started: sent()
        case .handedToApp:
            note = "Copied. Paste it into the session (⌘V)."
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { sent() }
        case .failed: failed = true
        }
    }
}


/// A one-line text field that sends on Return and lets the owner take an image off the clipboard when pasting.
private struct IslandReplyField: NSViewRepresentable {
    @Binding var text: String
    var onSubmit: () -> Void
    var onPasteImage: () -> Bool

    final class Field: NSTextView {
        var onSubmit: () -> Void = {}
        var onPasteImage: () -> Bool = { false }

        override func paste(_ sender: Any?) {
            if onPasteImage() { return }
            pasteAsPlainText(sender)
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "v" {
                paste(nil)
                return true
            }
            return super.performKeyEquivalent(with: event)
        }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == 36 || event.keyCode == 76, !event.modifierFlags.contains(.shift) { onSubmit() } else { super.keyDown(with: event) }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: IslandReplyField
        init(_ parent: IslandReplyField) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let view = Field(frame: NSRect(x: 0, y: 0, width: 300, height: 22))
        view.delegate = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = .systemFont(ofSize: 12.5)
        view.textColor = NSColor(IslandLamp.cream)
        view.insertionPointColor = NSColor(IslandLamp.glow)
        view.textContainerInset = NSSize(width: 0, height: 3)
        // One line that scrolls sideways; the view must have a real size or it cannot be clicked.
        view.minSize = NSSize(width: 0, height: 22)
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: 22)
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: 22)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? Field else { return }
        view.onSubmit = onSubmit
        view.onPasteImage = onPasteImage
        if view.string != text { view.string = text }
    }
}
