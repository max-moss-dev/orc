import ApplicationServices
import SwiftUI

/// The black shape around the notch. Closed with an activity, it widens into two ears beside the camera (icon left,
/// short value right); on hover it opens downwards into the app's island page or its native card.
struct IslandView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var service: IslandService

    private var geometry: IslandGeometry { service.geometry }
    private var phase: IslandService.Phase { service.phase(in: store) }
    private var size: CGSize { service.size(in: store) }
    private var displayed: MiniAppDefinition? { service.displayedApp(in: store) }

    var body: some View {
        ZStack(alignment: .top) {
            if phase != .idle || !geometry.hasNotch {
                IslandShape(radius: phase == .open ? 22 : 10)
                    .fill(Color.black)
                    .frame(width: size.width, height: size.height)
                    .opacity(phase == .idle ? 0 : 1)
            }
            VStack(spacing: 0) {
                topStrip.frame(width: size.width, height: geometry.notch.height)
                Group {
                    if service.showingSettings && phase == .open {
                        IslandSettingsView(store: store, service: service).transition(OrcMotion.arrive)
                    } else {
                        carousel
                    }
                }
                .frame(width: size.width, height: max(0, size.height - geometry.notch.height), alignment: .top)
                .clipped()
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(IslandShape(radius: phase == .open ? 22 : 10))
        }
        .frame(width: IslandGeometry.windowWidth, height: geometry.windowFrame.height, alignment: .top)
        .environment(\.colorScheme, .dark)
        // The animation for a change is the one for where it is going: open springs out with a bounce, closing settles fast.
        .animation(phase == .open ? IslandMotion.open : phase == .compact ? OrcMotion.gentle : IslandMotion.close, value: phase)
        .animation(phase == .open ? IslandMotion.open : phase == .compact ? OrcMotion.gentle : IslandMotion.close, value: size)
    }

    /// The row level with the notch: ears when closed, the app switcher when open. The middle is the camera.
    @ViewBuilder private var topStrip: some View {
        HStack(spacing: 0) {
            Group {
                if phase == .open, service.showingSettings {
                    Text("Island").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.85)).transition(OrcMotion.arrive)
                } else if phase == .open { switcher.transition(OrcMotion.arrive) } else if phase == .compact, let shown = service.compactActivity { leadingEar(shown).transition(OrcMotion.arrive) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: geometry.notch.width)
            Group {
                if phase == .compact, let shown = service.compactActivity { trailingEar(shown.content).transition(OrcMotion.arrive) }
                else if phase == .open {
                    HStack(spacing: 8) {
                        if !service.showingSettings { pageDots.padding(.trailing, 2) }
                        pinButton
                        settingsButton
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, phase == .open ? 18 : 12)
        .modifier(IslandStripTaps(behindContent: phase == .open,
                                  double: {
                                      guard let app = service.displayedApp(in: store) else { return }
                                      service.toggleApp(app.id, store: store)
                                  },
                                  single: { withAnimation(IslandMotion.open) { service.setOpen(true, store: store) } }))
        .contextMenu {
            if let app = service.displayedApp(in: store) {
                Button("Open \(app.name)") { service.openApp(app.id, store: store) }
            }
            Button("Island settings…") { OrcSettings.open(.island) }
        }
    }

    private func leadingEar(_ activity: IslandService.Activity) -> some View {
        let app = store.allMiniApps.first { $0.id == activity.appID }
        return HStack(spacing: 6) {
            Image(systemName: activity.content.icon ?? app?.icon ?? "app.dashed")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color(islandHex: activity.content.tint) ?? .white)
            if let width = service.earTitleWidth(in: store) {
                EarTitle(text: activity.content.title, width: width, scrolls: service.titleMode(in: store) == .scroll)
                    .transition(.opacity)
            }
        }
    }

    @ViewBuilder private func trailingEar(_ content: IslandContent) -> some View {
        HStack(spacing: 6) {
            if let progress = content.progress {
                IslandRing(progress: progress, tint: Color(islandHex: content.tint) ?? .white).frame(width: 14, height: 14)
            }
            if let trailing = content.trailing {
                Text(trailing).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(.white).lineLimit(1)
            }
        }
    }

    /// Icons of the island apps, when there is more than one to choose from.
    @ViewBuilder private var switcher: some View {
        let apps = service.islandApps(in: store)
        if apps.count > 1 {
            HStack(spacing: 6) {
                ForEach(apps.prefix(5), id: \.id) { app in
                    Button { withAnimation(IslandMotion.swipe) { service.select(app.id, store: store) } } label: {
                        Image(systemName: app.icon.isEmpty ? "app.dashed" : app.icon)
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.white.opacity(app.id == displayed?.id ? 0.22 : 0.06)))
                            .foregroundStyle(.white.opacity(app.id == displayed?.id ? 1 : 0.6))
                    }
                    .buttonStyle(.plain)
                    .help(app.name)
                }
            }
        } else if let app = displayed {
            Text(app.name).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
        }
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

    /// Which island app is showing, when there are several to swipe between.
    @ViewBuilder private var pageDots: some View {
        let apps = service.islandApps(in: store)
        if apps.count > 1 {
            HStack(spacing: 5) {
                ForEach(apps.prefix(8), id: \.id) { app in
                    Circle().fill(Color.white.opacity(app.id == displayed?.id ? 0.9 : 0.25)).frame(width: 5, height: 5)
                }
            }
            .help("Swipe sideways with two fingers to switch apps")
        }
    }

    /// Every island app's content (its page, or the native card) sits in one row; a swipe slides the row so the shown app
    /// leaves one way while the next comes in from the other. Opening the island lowers all of it the same short way.
    /// Pages stay loaded while the island is on, so they can keep the closed island up to date.
    private var carousel: some View {
        let apps = service.islandApps(in: store)
        let shownIndex = apps.firstIndex { $0.id == displayed?.id } ?? 0
        let width = max(IslandGeometry.openWidth, geometry.notch.width + IslandGeometry.earWidth * 2)
        let open = phase == .open
        return ZStack(alignment: .top) {
            ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                let visible = open && index == shownIndex
                slot(for: app, visible: visible, width: width)
                    .frame(width: width)
                    .offset(x: CGFloat(index - shownIndex) * width, y: open ? 0 : -IslandMotion.appearOffset)
                    .scaleEffect(open ? 1 : 0.94, anchor: .top)
                    .blur(radius: open ? 0 : 6)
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

    @ViewBuilder private func slot(for app: MiniAppDefinition, visible: Bool, width: CGFloat) -> some View {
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
        let tint = Color(islandHex: content?.tint) ?? .white
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: content?.icon ?? (app.icon.isEmpty ? "app.dashed" : app.icon))
                    .font(.system(size: 20, weight: .semibold)).foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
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
                if let trailing = content?.trailing {
                    Text(trailing).font(.system(size: 18, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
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
                        Button { service.sendAction(action, to: app.id, store: store) } label: {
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
    }
}

/// Single and double taps on the notch row. With buttons in the row (the open island: app icons, pin) the taps go on a
/// layer behind it: a double-tap gesture on the row itself makes every button wait out the double-click interval.
/// The closed island has only icons and text in the row, so the taps sit on the row and catch clicks on them too.
private struct IslandStripTaps: ViewModifier {
    let behindContent: Bool
    let double: () -> Void
    let single: () -> Void

    func body(content: Content) -> some View {
        if behindContent {
            content.background {
                Color.clear.contentShape(Rectangle())
                    .onTapGesture(count: 2, perform: double)
                    .onTapGesture(perform: single)
            }
        } else {
            content.contentShape(Rectangle())
                .onTapGesture(count: 2, perform: double)
                .onTapGesture(perform: single)
        }
    }
}

/// The title beside the closed island's icon. When it is wider than its space it is cut with an ellipsis, or, in the
/// scrolling mode, slides back and forth.
private struct EarTitle: View {
    let text: String
    let width: CGFloat
    let scrolls: Bool
    @State private var shift: CGFloat = 0

    private var natural: CGFloat { IslandService.textWidth(text, .systemFont(ofSize: 12, weight: .semibold)) }

    var body: some View {
        let label = Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
        Group {
            if scrolls && natural > width {
                label.fixedSize().offset(x: shift)
                    .frame(width: width, alignment: .leading).clipped()
                    .task(id: text) { await run() }
            } else {
                label.truncationMode(.tail).frame(width: width, alignment: .leading)
            }
        }
        .id(text)
    }

    /// Rests most of the time: waits, slides to the end, waits, slides back, then rests for a good while before the next pass.
    private func run() async {
        let distance = natural - width
        let travel = Double(distance) / 18 + 0.4
        shift = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            withAnimation(.easeInOut(duration: travel)) { shift = -distance }
            try? await Task.sleep(nanoseconds: UInt64((travel + 2) * 1_000_000_000))
            withAnimation(.easeInOut(duration: travel)) { shift = 0 }
            try? await Task.sleep(nanoseconds: UInt64((travel + 14) * 1_000_000_000))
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

/// Flat top, rounded bottom corners, like the notch it grows out of.
struct IslandShape: Shape {
    var radius: CGFloat

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.height / 2, rect.width / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

private extension Color {
    init?(islandHex hex: String?) {
        guard let hex, hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}
