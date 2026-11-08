import SwiftUI

/// The island's settings, shown inside the open island in place of the app (the gear in its corner): which apps the
/// island carries, how it opens, and how much of a title the closed island shows.
struct IslandSettingsView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var service: IslandService

    var body: some View {
        let apps = service.islandCapableApps(in: store)
        VStack(alignment: .leading, spacing: 11) {
            row("Apps") {
                if apps.isEmpty {
                    Text("No app has an island yet").font(.system(size: 12)).foregroundStyle(.white.opacity(0.45))
                } else {
                    chips {
                        ForEach(apps, id: \.id) { app in
                            let shown = service.isShown(app.id, in: store)
                            IslandChip(title: app.name, icon: app.icon.isEmpty ? "app.dashed" : app.icon, on: shown, check: true) {
                                withAnimation(OrcMotion.snappy) { store.setIslandApp(app.id, shown: !shown) }
                            }
                            .help(shown ? "Shown in the island: click to take \(app.name) out" : "Click to show \(app.name) in the island")
                        }
                    }
                }
            }
            row("Opens on") {
                chips {
                    ForEach(IslandOpenMode.allCases) { mode in
                        IslandChip(title: mode.title, on: service.openMode(in: store) == mode) {
                            withAnimation(OrcMotion.snappy) { store.setIslandOpenMode(mode) }
                        }
                        .help(mode.help)
                    }
                }
            }
            row("Closed") {
                chips {
                    ForEach(IslandTitleMode.allCases) { mode in
                        IslandChip(title: mode.title, on: service.titleMode(in: store) == mode) {
                            withAnimation(OrcMotion.snappy) { store.setIslandTitleMode(mode) }
                        }
                        .help(mode.help)
                    }
                }
            }
            HStack {
                Spacer()
                Button {
                    withAnimation(IslandMotion.close) { service.setOpen(false, store: store) }
                    OrcSettings.open(.island)
                } label: {
                    HStack(spacing: 4) {
                        Text("All island settings")
                        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.45))
                .frame(width: 62, alignment: .leading)
            content()
        }
    }

    /// A row of chips that scrolls sideways when it does not fit, with soft fades at the edges.
    private func chips<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) { content() }.padding(.horizontal, 2).padding(.vertical, 1)
        }
        .mask(
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 6)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 14)
            }
        )
    }
}

/// One choice in the island's settings: a capsule, filled when on. With `check`, it reads as a checkbox.
private struct IslandChip: View {
    let title: String
    var icon: String?
    let on: Bool
    var check = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 10.5, weight: .semibold))
                }
                Text(title).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                if check {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(on ? 0.95 : 0.35))
                }
            }
            .foregroundStyle(.white.opacity(on ? 0.95 : 0.55))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Capsule().fill(Color.white.opacity(on ? 0.18 : (hovering ? 0.1 : 0.06))))
            .overlay(Capsule().strokeBorder(Color.white.opacity(on ? 0.16 : 0.06), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering = $0 }
        .animation(OrcMotion.snappy, value: on)
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
