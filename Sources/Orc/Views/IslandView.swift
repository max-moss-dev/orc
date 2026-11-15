import ApplicationServices
import CoreImage
import SwiftUI

/// The black shape around the notch. Closed with an activity, it widens into two ears beside the camera (icon left,
/// short value right); on hover it opens downwards into the app's island page or its native card.
struct IslandView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var service: IslandService
    @ObservedObject private var artwork = IslandArtworkStore.shared
    @Namespace private var glyphs

    private var geometry: IslandGeometry { service.geometry }
    private var phase: IslandService.Phase { service.phase(in: store) }
    private var size: CGSize { service.size(in: store) }
    private var displayed: MiniAppDefinition? { service.displayedApp(in: store) }
    private var page: IslandService.Page? { service.displayedPage(in: store) }
    /// The closed island's ears may differ in width, which moves its centre off the notch's.
    private var shift: CGFloat { service.centerShift(in: store) }
    private var radius: CGFloat { IslandService.radius(for: phase) }
    /// The shoulders into the menu bar widen as the island grows, so the top morphs with the body.
    private var shoulder: CGFloat { phase == .open || phase == .banner ? IslandGeometry.flare : phase == .preview ? 9 : phase == .idle ? 0 : 6 }
    /// Nothing to show on a Mac without a notch: the island is shrunk away.
    private var hidden: Bool { phase == .idle && !geometry.hasNotch }
    private var lifted: Bool { phase == .open || phase == .banner }
    /// The animation for a change is the one for where it is going: open and the announcement spring out with a bounce,
    /// settling into the closed island is gentle, going away is fast.
    private var motion: Animation {
        switch phase {
        case .open, .banner: IslandMotion.open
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
                    .fill(Color.black)
                    .frame(width: size.width + IslandGeometry.flare * 2, height: size.height)
                    .scaleEffect(x: hidden ? 0.2 : 1, y: hidden ? 0.1 : 1, anchor: .top)
                    // Open, the island floats a little over what is below it.
                    .shadow(color: .black.opacity(lifted ? 0.45 : 0), radius: lifted ? 14 : 0, y: lifted ? 6 : 0)
                    .overlay { if service.hasAlarm { IslandAlarmGlow(radius: radius, shoulder: shoulder) } }
                    .offset(x: shift)
                    .opacity(hidden ? 0 : 1)
            VStack(spacing: 0) {
                topStrip.frame(width: size.width, height: geometry.notch.height)
                ZStack(alignment: .top) {
                    if service.showingSettings && phase == .open {
                        IslandSettingsView(store: store, service: service).transition(OrcMotion.arrive)
                    } else {
                        carousel
                    }
                    if phase == .preview, let shown = service.compactActivity {
                        IslandPreviewLine(activity: shown, app: store.allMiniApps.first { $0.id == shown.appID })
                            .transition(OrcMotion.arrive)
                            .contentShape(Rectangle())
                            .onTapGesture { withAnimation(IslandMotion.open) { service.setOpen(true, store: store) } }
                    } else if phase == .banner, let shown = service.announcedActivity {
                        IslandBanner(activity: shown, app: store.allMiniApps.first { $0.id == shown.appID }, service: service, store: store)
                            .id(shown.id)
                            .transition(OrcMotion.arrive)
                            .contentShape(Rectangle())
                            .onTapGesture { withAnimation(IslandMotion.open) { service.setOpen(true, store: store) } }
                    }
                }
                .frame(width: size.width, height: max(0, size.height - geometry.notch.height), alignment: .top)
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
        .animation(motion, value: size)
    }

    /// The row level with the notch: ears when closed; open, the way back to the overview, the pin and the settings. The middle is the camera.
    @ViewBuilder private var topStrip: some View {
        Group {
            if phase == .hud, let hud = service.hud { hudRow(hud) }
            else if phase == .compact || phase == .preview, let first = service.compactActivity { compactRow(first) } else { openRow }
        }
        .modifier(IslandStripTaps(behindContent: phase == .open,
                                  single: { withAnimation(IslandMotion.open) { service.setOpen(true, store: store) } }))
        .contextMenu {
            if let id = (phase == .open ? page?.appID : service.compactActivity?.appID) {
                IslandAppContextMenu(appID: id, store: store)
                Divider()
            }
            Button { OrcSettings.open(.island) } label: { Label("Island settings…", systemImage: "gearshape") }
        }
    }

    private var openRow: some View {
        HStack(spacing: 0) {
            Group {
                if phase == .open, service.showingSettings {
                    Text("Island").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.85)).transition(OrcMotion.arrive)
                } else if phase == .open { openLeading.transition(OrcMotion.arrive) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: geometry.notch.width)
            HStack(spacing: 8) {
                if phase == .open {
                    // An app's page: + to start something, pin, and ✕ (close it in the island) where the gear would be.
                    // The list and the launcher: + and the island's settings.
                    addButton
                    if page?.appID != nil, !service.showingSettings {
                        pinButton
                        closeButton
                    } else {
                        settingsButton
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 14)
    }

    /// Closed: one activity, its mark left of the camera and its value right of it. Each ear is only as wide as what it holds.
    private func compactRow(_ shown: IslandService.Activity) -> some View {
        // The preview keeps the row, with both ears as wide as the wider one (the island stays centred on the notch).
        let ears = phase == .preview ? { let ear = service.previewEar(in: store); return (left: ear, right: ear) }() : service.compactEars(in: store)
        return HStack(spacing: 0) {
            glyph(shown)
                .matchedGeometryEffect(id: "glyph-\(shown.appID)", in: glyphs)
                .padding(.leading, IslandGeometry.earPadding)
                .frame(width: ears.left, alignment: .leading)
            Color.clear.frame(width: geometry.notch.width)
            value(shown.content)
                .padding(.trailing, IslandGeometry.earPadding)
                .frame(width: ears.right, alignment: .trailing)
        }
        .id(shown.id)
        .transition(IslandMotion.ears)
    }

    /// A system change in the notch row itself, like the macOS overlay moved into the notch: symbol and name left of
    /// the camera, a slim level bar (or the value) right of it.
    private func hudRow(_ hud: IslandHUD) -> some View {
        let ear = service.hudEar
        return HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: hud.icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 18).compatSymbolReplace()
                Text(hud.label).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1).fixedSize()
            }
            .padding(.leading, IslandGeometry.earPadding)
            .frame(width: ear, alignment: .leading)
            Color.clear.frame(width: geometry.notch.width)
            Group {
                if let level = hud.level {
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.2))
                        Capsule().fill(Color.white).frame(width: max(5, IslandGeometry.hudBar * level))
                    }
                    .frame(width: IslandGeometry.hudBar, height: 5)
                    .animation(OrcMotion.snappy, value: level)
                } else {
                    Text(hud.text).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.8)).lineLimit(1).fixedSize()
                }
            }
            .padding(.trailing, IslandGeometry.earPadding)
            .frame(width: ear, alignment: .trailing)
        }
        .id(hud.kind)
        .transition(IslandMotion.ears)
    }

    /// An activity's mark: its cover, else its icon in its tint.
    @ViewBuilder private func glyph(_ activity: IslandService.Activity) -> some View {
        let app = store.allMiniApps.first { $0.id == activity.appID }
        if let image = activity.content.image {
            IslandArtwork(source: image, size: IslandGeometry.compactArtwork, radius: 6)
        } else {
            Image(systemName: activity.content.icon ?? (app?.icon.isEmpty == false ? app!.icon : "app.dashed"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(islandHex: activity.content.tint) ?? .white)
                .frame(width: 15)
        }
    }

    /// An activity's value: a moving equalizer for media (how far into a song matters less than that it plays), else
    /// the ring and the live time or text.
    @ViewBuilder private func value(_ content: IslandContent) -> some View {
        if content.style == .media {
            IslandEqualizer(playing: content.playing ?? true, tint: artwork.tint(for: content))
        } else {
            HStack(spacing: IslandGeometry.chipSpacing) {
                if let progress = content.progress {
                    IslandRing(progress: progress, tint: Color(islandHex: content.tint) ?? .white).frame(width: 14, height: 14)
                }
                IslandLiveText(content: content) { text in
                    Text(text).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(.white).lineLimit(1).fixedSize()
                }
            }
        }
    }

    /// Left of the camera when open: on an app's page, the way back to the overview with the app's name; on the
    /// overview, how many things are active.
    /// Left of the camera when open. On an app (or the launcher) with a list behind it: a back arrow and how many
    /// things run. On the list: each running app's icon, a click opens it.
    @ViewBuilder private var openLeading: some View {
        let home = service.homePage(in: store)
        if let page, page != .overview, home == .overview || page == .launcher {
            Button {
                withAnimation(IslandMotion.swipe) {
                    if let home { service.select(home, store: store) } else { service.setOpen(false, store: store) }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold))
                    Text(backTitle).font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize()
                }
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 9).frame(height: 22)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Back")
        } else if page == .overview {
            let apps = service.pages(in: store).compactMap(\.appID)
                .filter { id in service.activity(for: id) != nil }
            let running = service.islandApps(in: store).filter { service.activity(for: $0.id) != nil }.map(\.id)
            let items = Array((running + apps.filter { !running.contains($0) }).prefix(3))
            HStack(spacing: 4) {
                ForEach(items, id: \.self) { id in
                    Button { withAnimation(IslandMotion.swipe) { service.launch(id, store: store) } } label: {
                        Image(systemName: icon(for: .app(id)))
                            .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
                            // The ear's mark flies here when the island opens.
                            .matchedGeometryEffect(id: "glyph-\(id)", in: glyphs)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.white.opacity(0.06)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .help(store.miniApp(with: id)?.name ?? "")
                    .contextMenu { IslandAppContextMenu(appID: id, store: store) }
                }
            }
        }
    }

    /// The back arrow's text: how many things run, or "Back" when nothing does.
    private var backTitle: String {
        let count = service.overviewActivities.count
        return count == 0 ? "Back" : "\(count) running"
    }

    private func open(_ item: IslandService.Page) {
        if let id = item.appID, item != service.homePage(in: store) { service.launch(id, store: store) } else { service.select(item, store: store) }
    }

    private func icon(for item: IslandService.Page) -> String {
        switch item {
        case .overview: "list.bullet"
        case .launcher: "plus"
        case .app(let id): store.miniApp(with: id).map { $0.icon.isEmpty ? "app.dashed" : $0.icon } ?? "app.dashed"
        }
    }

    /// On an app's page: takes that app's process out of the island (the row's right-click menu does the same on the
    /// overview). The island closes when nothing is left to show.
    @ViewBuilder private var closeButton: some View {
        if !service.showingSettings, let id = page?.appID, let shown = service.activity(for: id) {
            let tracked = service.isTracked(id, in: store)
            Button {
                withAnimation(IslandMotion.close) {
                    service.dismiss(shown)
                    if service.pages(in: store).isEmpty { service.setOpen(false, store: store) }
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(tracked ? "Remove from the island" : "Hide until it starts again")
        }
    }

    /// Opens the launcher, and back.
    private var addButton: some View {
        let onLauncher = page == .launcher
        return Button {
            withAnimation(IslandMotion.swipe) {
                if onLauncher, let home = service.homePage(in: store) { service.select(home, store: store) }
                else if onLauncher { service.setOpen(false, store: store) }
                else { service.select(.launcher, store: store) }
            }
        } label: {
            Image(systemName: onLauncher ? "xmark" : "plus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white.opacity(onLauncher ? 0.95 : 0.55))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(onLauncher ? 0.18 : 0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(onLauncher ? "Back" : "Apps: start something new (or swipe left)")
    }

    /// Opens the island's own settings in place of the app, and back.
    private var settingsButton: some View {
        Button { withAnimation(OrcMotion.snappy) { service.showingSettings.toggle() } } label: {
            Image(systemName: service.showingSettings ? "xmark" : "gearshape.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(service.showingSettings ? 0.95 : 0.55))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(service.showingSettings ? 0.18 : 0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(service.showingSettings ? "Back to the app" : "Island settings")
    }

    /// Keeps the full view open, wherever the pointer goes, until it is pressed again.
    private var pinButton: some View {
        Button { withAnimation(OrcMotion.snappy) { service.setPinned(!service.pinned, store: store) } } label: {
            Image(systemName: service.pinned ? "pin.fill" : "pin")
                .font(.system(size: 11, weight: .semibold))
                .rotationEffect(.degrees(service.pinned ? 0 : 45))
                .foregroundStyle(.white.opacity(service.pinned ? 0.95 : 0.55))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(service.pinned ? 0.18 : 0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(service.pinned ? "Unpin: the island closes when the pointer leaves again" : "Pin: keep the island open")
    }

    /// Every island app's content (its page, or the native card) sits in one row; a swipe slides the row so the shown app
    /// leaves one way while the next comes in from the other. Opening the island lowers all of it the same short way.
    /// Pages stay loaded while the island is on, so they can keep the closed island up to date.
    private var carousel: some View {
        // The launcher sits to the right of the pages for the slide, though only + reaches it.
        let pages = service.pages(in: store) + [.launcher]
        let shownIndex = pages.firstIndex { $0 == page } ?? 0
        let width = max(IslandGeometry.openWidth, geometry.notch.width + IslandGeometry.earWidth * 2)
        let open = phase == .open
        // One slot per island app for as long as the app is in the island, whether it runs something or not: an island
        // page must not reload when its app starts or stops (a reload ends its status, which would hide it again).
        // Slots not among the pages stay loaded out of sight, so their pages can start a status by themselves.
        let slots: [IslandService.Page] = [.overview] + service.islandApps(in: store).map { .app($0.id) } + [.launcher]
        return ZStack(alignment: .top) {
            ForEach(slots, id: \.self) { item in
                let index = pages.firstIndex(of: item)
                let visible = open && index == shownIndex
                slot(for: item, visible: visible, width: width)
                    .frame(width: width)
                    .offset(x: CGFloat((index ?? shownIndex) - shownIndex) * width + service.dragOffset, y: open ? 0 : -IslandMotion.appearOffset)
                    .scaleEffect(open ? 1 : 0.9, anchor: .top)
                    .blur(radius: open ? min(abs(service.dragOffset) / 10, 4) : 10)
                    .opacity(visible ? 1 : 0)
                    .animation(open ? IslandMotion.contentIn : IslandMotion.contentOut, value: open)
                    .allowsHitTesting(visible)
            }
        }
        .frame(width: width, alignment: .top)
        .animation(IslandMotion.swipe, value: shownIndex)
        .frame(width: size.width, height: max(0, size.height - geometry.notch.height), alignment: .top)
        .clipped()
    }

    @ViewBuilder private func slot(for item: IslandService.Page, visible: Bool, width: CGFloat) -> some View {
        if item == .overview {
            IslandOverview(service: service, store: store, shown: visible)
        } else if item == .launcher {
            IslandLauncher(service: service, store: store)
        } else if let app = item.appID.flatMap({ id in store.allMiniApps.first { $0.id == id } }) {
            appSlot(for: app, visible: visible, width: width)
        }
    }

    @ViewBuilder private func appSlot(for app: MiniAppDefinition, visible: Bool, width: CGFloat) -> some View {
        if app.runtimeWebManifest?.entry(for: .island) != nil {
            RuntimeWebAppHostView(store: store, miniApp: app, isActive: visible, surface: .island)
                .frame(width: width, height: service.pageHeights[app.id] ?? IslandGeometry.defaultPageHeight)
        } else {
            NativeIslandCard(app: app, content: service.activity(for: app.id)?.content, service: service, store: store)
        }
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
                    Image(systemName: content.icon ?? "music.note")
                        .font(.system(size: 22, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
                        .frame(width: IslandGeometry.mediaArtwork, height: IslandGeometry.mediaArtwork)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.08)))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(content.title.isEmpty ? app.name : content.title)
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    if let subtitle = content.subtitle {
                        Text(subtitle).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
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
                            Capsule().fill(Color.white.opacity(0.14))
                            Capsule().fill(Color.white.opacity(0.85)).frame(width: max(3, proxy.size.width * progress))
                        }
                    }
                    .frame(height: 4)
                    .animation(.linear(duration: 1), value: progress)
                    if let duration = content.duration {
                        Text("-" + IslandContent.clock((1 - progress) * duration)).frame(minWidth: 34, alignment: .trailing)
                    }
                }
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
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
        let tint = Color(islandHex: content?.tint) ?? .white
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if let image = content?.image {
                    IslandArtwork(source: image, size: 38, radius: 10)
                } else {
                    Image(systemName: content?.icon ?? (app.icon.isEmpty ? "app.dashed" : app.icon))
                        .font(.system(size: 20, weight: .semibold)).foregroundStyle(tint)
                        .frame(width: 38, height: 38)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(content?.title.isEmpty == false ? content!.title : app.name)
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    if let subtitle = content?.subtitle {
                        Text(subtitle).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    } else if content == nil {
                        Text("Nothing running").font(.system(size: 12)).foregroundStyle(.white.opacity(0.45))
                    }
                }
                Spacer(minLength: 8)
                if let content {
                    IslandLiveText(content: content) { text in
                        Text(text).font(.system(size: 18, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                    }
                }
            }
            if let progress = content?.progress {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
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
                                .background(Capsule().fill(Color.white.opacity(0.12)))
                                .foregroundStyle(.white)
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

    var body: some View {
        let rows = service.overviewActivities
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: IslandGeometry.overviewSpacing) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, activity in
                    IslandActivityRow(activity: activity, app: store.allMiniApps.first { $0.id == activity.appID },
                                      service: service, store: store)
                        .modifier(IslandMotion.Stagger(index: index, shown: shown))
                        .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                }
            }
            .animation(OrcMotion.snappy, value: rows.map(\.id))
        }
        .scrollDisabled(IslandGeometry.overviewHeight(rows.map(\.content)) <= IslandGeometry.maxBodyHeight)
        .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 10)
    }
}

/// The launcher behind + in the open island: every island app as a tile. A tile opens the app's island page (or card)
/// right here, to start something. Apps already running something are not offered.
/// Right-click a tile: Keep in the island / Remove from the island (the app hears `orc.island.tracked()` / `track`).
private struct IslandLauncher: View {
    @ObservedObject var service: IslandService
    @ObservedObject var store: AppStore

    var body: some View {
        let apps = service.launcherApps(in: store)
        Group {
            if apps.isEmpty {
                Text("Every app is running something")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.45))
                    .frame(maxWidth: .infinity, minHeight: IslandGeometry.launcherTile)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: IslandGeometry.launcherColumns), spacing: 6) {
                    ForEach(apps, id: \.id) { app in
                        let tracked = service.isTracked(app.id, in: store)
                        IslandLauncherTile(app: app, running: false, tracked: tracked) {
                            withAnimation(IslandMotion.swipe) { service.launch(app.id, store: store) }
                        }
                        .contextMenu { IslandAppContextMenu(appID: app.id, store: store) }
                    }
                }
            }
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 12)
    }
}

private struct IslandLauncherTile: View {
    let app: MiniAppDefinition
    let running: Bool
    var tracked = false
    let perform: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: perform) {
            VStack(spacing: 6) {
                Image(systemName: app.icon.isEmpty ? "app.dashed" : app.icon)
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.white.opacity(hovering ? 0.16 : 0.09)))
                    .overlay(alignment: .bottomTrailing) {
                        if running { Circle().fill(Color.green).frame(width: 8, height: 8).overlay(Circle().stroke(Color.black, lineWidth: 1.5)) }
                    }

                Text(app.name).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: IslandGeometry.launcherTile)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help("Open \(app.name)")
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// One activity on the overview: cover or icon, title and subtitle, live time or equalizer, the app's buttons as icons,
/// and for something waiting an orange mark and a close button. A thin line under it shows progress.
private struct IslandActivityRow: View {
    let activity: IslandService.Activity
    let app: MiniAppDefinition?
    @ObservedObject var service: IslandService
    @ObservedObject var store: AppStore
    @State private var hovering = false
    @State private var revealed = false

    var body: some View {
        if activity.content.alarm { alarmBody } else { rowBody }
    }

    /// An alarm or a question is never cut short: full title and text, and buttons that say what they do.
    private var alarmBody: some View {
        let content = activity.content
        let tint = Color(islandHex: content.tint) ?? .white
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                leading(content, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(content.title.isEmpty ? app?.name ?? "" : content.title)
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text(content.subtitle ?? app?.name ?? "")
                        .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.6))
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
            .padding(.leading, 42)
        }
        .frame(height: IslandGeometry.alarmRow, alignment: .top)
        .padding(.top, 4)
    }

    private var rowBody: some View {
        let content = activity.content
        let tint = Color(islandHex: content.tint) ?? .white
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                leading(content, tint: tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text(content.title.isEmpty ? app?.name ?? "" : content.title)
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(content.subtitle ?? app?.name ?? "")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength: 4)
                if content.style == .media {
                    IslandEqualizer(playing: content.playing ?? true, tint: IslandArtworkStore.shared.tint(for: content))
                } else {
                    IslandLiveText(content: content) { text in
                        Text(text).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1).fixedSize()
                    }
                }
                HStack(spacing: 2) {
                    ForEach(content.actions, id: \.id) { action in
                        IslandRowButton(icon: action.icon, title: action.title) {
                            service.sendAction(action, to: activity.appID, key: activity.key, store: store)
                        }
                    }
                    // Something waiting always has its close button; something running shows a remove button after a
                    // right-click on its row.
                    if activity.waits {
                        IslandRowButton(icon: "xmark", title: "Dismiss", small: true) {
                            withAnimation(OrcMotion.snappy) { service.dismiss(activity) }
                        }
                        .transition(.opacity)
                    } else if revealed {
                        Button { withAnimation(OrcMotion.snappy) { service.dismiss(activity) } } label: {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 24, height: 24)
                                .background(Circle().fill(Color.red.opacity(0.85)))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help(service.isTracked(activity.appID, in: store) ? "Remove from the island" : "Close: hide until it starts again")
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                }
            }
            .frame(height: IslandGeometry.overviewRow)
            if let progress = content.progress {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule().fill(content.style == .media ? Color.white.opacity(0.8) : tint).frame(width: max(2, proxy.size.width * progress))
                    }
                }
                .frame(height: 2)
                .padding(.leading, 42)
                .padding(.bottom, IslandGeometry.overviewProgress - 2)
                .animation(.linear(duration: 1), value: progress)
            }
        }
        // A soft highlight under the pointer says the row can be clicked (it opens the app's page).
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(hovering ? 0.06 : 0)).padding(.horizontal, -6))
        .contentShape(Rectangle())
        .onTapGesture {
            service.focus(activity.appID, explicit: true)
            withAnimation(IslandMotion.swipe) { service.launch(activity.appID, store: store) }
        }
        // Closing a running process is rare and should not sit under the pointer: a right-click reveals its button.
        .overlay { IslandRightClick { withAnimation(OrcMotion.snappy) { revealed.toggle() } } }
        .onHover { hovering = $0; if !$0 { withAnimation(OrcMotion.snappy) { revealed = false } } }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }

    @ViewBuilder private func leading(_ content: IslandContent, tint: Color) -> some View {
        Group {
            if let image = content.image {
                IslandArtwork(source: image, size: 32, radius: 8)
            } else {
                Image(systemName: content.icon ?? (app?.icon.isEmpty == false ? app!.icon : "app.dashed"))
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
            }
        }
        .overlay(alignment: .topTrailing) {
            if activity.waits {
                Circle().fill(Color.orange).frame(width: 8, height: 8)
                    .overlay(Circle().stroke(Color.black, lineWidth: 1.5)).offset(x: 3, y: -3)
            }
        }
    }
}

/// Catches right-clicks only: every other click passes through to the views under it.
private struct IslandRightClick: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> CatcherView { CatcherView(action: action) }
    func updateNSView(_ view: CatcherView, context: Context) { view.action = action }

    final class CatcherView: NSView {
        var action: () -> Void
        init(action: @escaping () -> Void) {
            self.action = action
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.type == .rightMouseDown || event.type == .rightMouseUp else { return nil }
            return super.hitTest(point)
        }
        override func rightMouseDown(with event: NSEvent) { action() }
        override func menu(for event: NSEvent) -> NSMenu? { nil }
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
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(primary ? Color.black : .white)
            .padding(.horizontal, 11).frame(height: 28)
            .background(Capsule().fill(primary ? tint.opacity(hovering ? 1 : 0.9) : Color.white.opacity(hovering ? 0.2 : 0.12)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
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
            .foregroundStyle(.white.opacity(hovering ? 1 : (small ? 0.55 : 0.8)))
            .frame(minWidth: 26, minHeight: 26)
            .padding(.horizontal, icon == nil ? 6 : 0)
            .background(Capsule().fill(Color.white.opacity(hovering ? 0.14 : (icon == nil ? 0.08 : 0))))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(title)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// A process that just started (or started waiting), announced for a few seconds below the notch: its mark, title,
/// subtitle and value, larger than the closed island shows them. Hovering opens the island as usual.
private struct IslandBanner: View {
    let activity: IslandService.Activity
    let app: MiniAppDefinition?
    @ObservedObject var service: IslandService
    @ObservedObject var store: AppStore

    var body: some View {
        let content = activity.content
        let tint = Color(islandHex: content.tint) ?? .white
        HStack(spacing: 12) {
            Group {
                if let image = content.image {
                    IslandArtwork(source: image, size: 34, radius: 8)
                } else {
                    Image(systemName: content.icon ?? (app?.icon.isEmpty == false ? app!.icon : "app.dashed"))
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(activity.waits ? .orange : tint)
                        .frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(content.title.isEmpty ? app?.name ?? "" : content.title)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(content.subtitle ?? app?.name ?? "")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            }
            Spacer(minLength: 6)
            if content.style == .media {
                IslandEqualizer(playing: content.playing ?? true, tint: IslandArtworkStore.shared.tint(for: content))
            } else {
                IslandLiveText(content: content) { text in
                    Text(text).font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(.white).fixedSize()
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: IslandGeometry.bannerHeight - 6, alignment: .center)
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
            Image(systemName: content.style == .media ? "music.note" : (content.icon ?? (app?.icon.isEmpty == false ? app!.icon : "app.dashed")))
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.6))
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

    var body: some View {
        GeometryReader { proxy in
            let natural = IslandService.textWidth(text, .systemFont(ofSize: 12, weight: .semibold))
            let label = Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
            Group {
                if natural > proxy.size.width {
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
            .foregroundStyle(.white.opacity(hovering ? 1 : 0.85))
            .frame(minWidth: prominent ? 44 : 36, minHeight: prominent ? 44 : 36)
            .padding(.horizontal, action.icon == nil ? 8 : 0)
            .background(Capsule().fill(Color.white.opacity(hovering ? 0.12 : 0)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(action.title)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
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
        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.white.opacity(0.1))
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
        return Color(islandHex: content.tint) ?? .white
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Each bar's own pair of waves (speeds and offsets) and how much it moves: the middle bars reach highest, the outer
    /// ones stay lower, like a level meter around a beat.
    private static let bars: [(a: Double, b: Double, c: Double, reach: Double)] =
        [(2.3, 5.1, 0.7, 0.55), (3.4, 6.7, 1.9, 0.8), (2.9, 7.9, 3.1, 1), (3.8, 6.1, 4.4, 0.8), (2.6, 5.6, 5.3, 0.55)]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 40, paused: !playing || reduceMotion)) { context in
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
        guard !reduceMotion else { return 3 + CGFloat(bar.reach) * 9 }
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
            Circle().stroke(Color.white.opacity(0.18), lineWidth: 2.5)
            Circle().trim(from: 0, to: progress).stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
        }
    }
}

/// A pulsing red edge around the island while an alarm waits for the user.
private struct IslandAlarmGlow: View {
    let radius: CGFloat
    let shoulder: CGFloat
    @State private var bright = false

    var body: some View {
        IslandShape(radius: radius, flare: IslandGeometry.flare, shoulder: shoulder)
            .stroke(Color(red: 0.89, green: 0.3, blue: 0.26).opacity(bright ? 0.95 : 0.3), lineWidth: bright ? 2.5 : 1.5)
            .shadow(color: Color(red: 0.89, green: 0.3, blue: 0.26).opacity(bright ? 0.8 : 0.2), radius: bright ? 14 : 4)
            .allowsHitTesting(false)
            .onAppear { withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { bright = true } }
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

    private var content: IslandContent { activity.content }
    private var app: MiniAppDefinition? { AppStore.shared.allMiniApps.first { $0.id == activity.appID } }
    private var symbol: String { content.icon ?? (app?.icon.isEmpty == false ? app!.icon : "app.dashed") }
    private var tint: Color { activity.waits ? .orange : Color(islandHex: content.tint) ?? .white }
    private var trailing: String? { content.trailingText(at: Date()) ?? content.trailing }

    var body: some View {
        VStack(spacing: 0) {
            Color.black.frame(height: top)
            if banner {
                Color.black.frame(height: notch.height)
                bannerRow.frame(width: size.width, height: size.height - notch.height, alignment: .top)
            } else {
                compactRow
            }
        }
        .frame(width: size.width, height: top + size.height, alignment: .top)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
    }

    private var bannerRow: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
            VStack(alignment: .leading, spacing: 1) {
                Text(content.title.isEmpty ? app?.name ?? "" : content.title)
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(content.subtitle ?? app?.name ?? "")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
            }
            Spacer(minLength: 6)
            if let trailing {
                Text(trailing).font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(.white).fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .frame(height: IslandGeometry.bannerHeight - 6, alignment: .center)
    }

    private var compactRow: some View {
        let ears = IslandService.ears(for: content)
        return HStack(spacing: 0) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
                .padding(.leading, IslandGeometry.earPadding)
                .frame(width: ears.left, alignment: .leading)
            Color.clear.frame(width: notch.width)
            Text(trailing ?? "").font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                .lineLimit(1).fixedSize()
                .padding(.trailing, IslandGeometry.earPadding)
                .frame(width: ears.right, alignment: .trailing)
        }
        .frame(width: size.width, height: notch.height)
    }
}
