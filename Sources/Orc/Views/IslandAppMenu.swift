import AppKit
import SwiftUI

/// What the right-click menu of an app in the island offers, in one place for the SwiftUI views (rows, header icons,
/// tiles, native cards) and the island's web pages (`OrcWebView.islandAppID`).
@MainActor
enum IslandAppMenu {
    struct Item {
        var title: String
        var icon: String
        var enabled = true
        var run: () -> Void
    }

    /// Groups of items, separated in the menu: open, the island, closing.
    static func groups(for appID: UUID, store: AppStore = .shared) -> [[Item]] {
        let service = IslandService.shared
        let running = service.activity(for: appID)
        let tracked = service.isTracked(appID, in: store)
        var island: [Item] = []
        if running != nil {
            island.append(Item(title: "Show in the notch", icon: "rectangle.topthird.inset.filled") { service.focus(appID, explicit: true) })
        }
        island.append(Item(title: tracked ? "Remove from the island" : "Keep in the island", icon: tracked ? "pin.slash" : "pin") {
            withAnimation(OrcMotion.snappy) { store.setIslandTracked(appID, tracked: !tracked) }
        })
        var close: [Item] = []
        if let running {
            close.append(Item(title: running.waits ? "Dismiss" : "Close", icon: "xmark.circle") {
                withAnimation(IslandMotion.close) {
                    service.dismiss(running)
                    if service.isOpen, service.pages(in: store).isEmpty { service.setOpen(false, store: store) }
                }
            })
        }
        let open = [Item(title: "Open in Orc", icon: "arrow.up.forward.app") {
            withAnimation(IslandMotion.close) { service.setOpen(false, store: store) }
            service.openApp(appID, store: store)
        }]
        return [open, island, close].filter { !$0.isEmpty }
    }

    /// The same menu for an AppKit view (the island's web pages), with the app's name and icon on top.
    static func fill(_ menu: NSMenu, appID: UUID, reload: (() -> Void)?) {
        menu.removeAllItems()
        if let app = AppStore.shared.miniApp(with: appID) {
            let title = NSMenuItem(title: app.name, action: nil, keyEquivalent: "")
            title.image = NSImage(systemSymbolName: app.icon.isEmpty ? "app.dashed" : app.icon, accessibilityDescription: nil)
            title.isEnabled = false
            menu.addItem(title)
            menu.addItem(.separator())
        }
        var groups = groups(for: appID)
        if let reload { groups.insert([Item(title: "Reload", icon: "arrow.clockwise", run: reload)], at: 1) }
        for (index, group) in groups.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for item in group { menu.addItem(ClosureMenuItem(item)) }
        }
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    @MainActor init(_ item: IslandAppMenu.Item) {
        run = item.run
        super.init(title: item.title, action: #selector(fire), keyEquivalent: "")
        target = self
        image = NSImage(systemSymbolName: item.icon, accessibilityDescription: nil)
        isEnabled = item.enabled
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { run() }
}

/// The island app menu as a SwiftUI context menu: the app's name on top, then each group with icons.
struct IslandAppContextMenu: View {
    let appID: UUID
    @ObservedObject var store: AppStore

    var body: some View {
        if let app = store.miniApp(with: appID) {
            Label(app.name, systemImage: app.icon.isEmpty ? "app.dashed" : app.icon).disabled(true)
            Divider()
        }
        let groups = IslandAppMenu.groups(for: appID, store: store)
        ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
            if index > 0 { Divider() }
            ForEach(Array(group.enumerated()), id: \.offset) { _, item in
                Button(action: item.run) { Label(item.title, systemImage: item.icon) }.disabled(!item.enabled)
            }
        }
    }
}
