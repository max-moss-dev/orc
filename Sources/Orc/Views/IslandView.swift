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
                ZStack(alignment: .top) {
                    pages
                    if phase == .open, let app = displayed, app.runtimeWebManifest?.entry(for: .island) == nil {
                        NativeIslandCard(app: app, content: service.activity(for: app.id)?.content, service: service, store: store)
                            .id(app.id)
                            .transition(slide)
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
        .animation(IslandMotion.open, value: phase)
        .animation(IslandMotion.open, value: size)
    }

    /// The row level with the notch: ears when closed, the app switcher when open. The middle is the camera.
    @ViewBuilder private var topStrip: some View {
        HStack(spacing: 0) {
            Group {
                if phase == .open { switcher } else if phase == .compact, let first = service.activities.first { leadingEar(first) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: geometry.notch.width)
            Group {
                if phase == .compact, let first = service.activities.first { trailingEar(first.content) }
                else if phase == .open {
                    HStack(spacing: 10) {
                        pageDots
                        coveredMenu
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, phase == .open ? 18 : 12)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(IslandMotion.open) { service.setOpen(true, store: store) } }
    }

    private func leadingEar(_ activity: IslandService.Activity) -> some View {
        let app = store.allMiniApps.first { $0.id == activity.appID }
        return Image(systemName: activity.content.icon ?? app?.icon ?? "app.dashed")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color(islandHex: activity.content.tint) ?? .white)
    }

    @ViewBuilder private func trailingEar(_ content: IslandContent) -> some View {
        if let trailing = content.trailing {
            Text(trailing).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(.white).lineLimit(1)
        } else if let progress = content.progress {
            IslandRing(progress: progress, tint: Color(islandHex: content.tint) ?? .white).frame(width: 14, height: 14)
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

    /// A swiped-to app comes in from the side the fingers moved away from.
    private var slide: AnyTransition {
        let edge: Edge = service.swipeDirection >= 0 ? .trailing : .leading
        return .asymmetric(insertion: .move(edge: edge).combined(with: .opacity),
                           removal: .move(edge: edge == .trailing ? .leading : .trailing).combined(with: .opacity))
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

    /// Other apps' menu bar items hidden under the ears; picking one uncovers it for a few seconds (and clicks it when
    /// Orc has Accessibility access).
    @ViewBuilder private var coveredMenu: some View {
        if !service.coveredItems.isEmpty {
            Menu {
                Section("Under the island") {
                    ForEach(service.coveredItems) { item in
                        Button { service.reveal(item, store: store) } label: {
                            if let icon = item.icon { Label { Text(item.name) } icon: { Image(nsImage: icon) } } else { Text(item.name) }
                        }
                    }
                }
                if !AXIsProcessTrusted() {
                    Divider()
                    Text("The island steps aside for 6 seconds so you can click the item")
                    Button("Allow Accessibility to name and click items…") {
                        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "menubar.rectangle").font(.system(size: 11, weight: .semibold))
                    Text("\(service.coveredItems.count)").font(.system(size: 10, weight: .semibold).monospacedDigit())
                }
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 7).frame(height: 20)
                .background(Capsule().fill(Color.white.opacity(0.1)))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Menu bar items covered by the island")
        }
    }

    /// Where a page sits when it is not the one showing: apps before the shown one wait on the left, the rest on the
    /// right, so a swipe slides the new page in from the side it is on.
    private func pageOffset(for app: MiniAppDefinition, width: CGFloat) -> CGFloat {
        guard let shown = displayed, app.id != shown.id else { return 0 }
        let apps = service.islandApps(in: store)
        let index = apps.firstIndex { $0.id == app.id } ?? 0
        let shownIndex = apps.firstIndex { $0.id == shown.id } ?? 0
        return (index < shownIndex ? -1 : 1) * width * 0.35
    }

    /// Island pages stay loaded while the island is on, so they can keep the closed island up to date.
    private var pages: some View {
        ZStack(alignment: .top) {
            ForEach(service.pageApps(in: store), id: \.id) { app in
                let visible = phase == .open && app.id == displayed?.id
                let width = max(IslandGeometry.openWidth, geometry.notch.width + IslandGeometry.earWidth * 2)
                RuntimeWebAppHostView(store: store, miniApp: app, isActive: visible, surface: .island)
                    .frame(width: width, height: service.pageHeights[app.id] ?? IslandGeometry.defaultPageHeight)
                    .offset(x: pageOffset(for: app, width: width))
                    .opacity(visible ? 1 : 0)
                    .allowsHitTesting(visible)
            }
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
