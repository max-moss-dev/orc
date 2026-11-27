import Foundation
import Testing
@testable import Orc

@MainActor
@Suite struct AppGroupTests {
    let defaults: UserDefaults
    let store: AppGroupStore

    init() {
        defaults = UserDefaults(suiteName: "orc-groups-" + UUID().uuidString)!
        store = AppGroupStore(defaults: defaults)
    }

    private func runtimeApp(_ name: String) -> MiniAppDefinition {
        MiniAppDefinition(kind: "runtimeWeb", name: name, source: .runtime, runtimeID: name.lowercased())
    }

    @Test func movingGroupsReordersAndPersists() throws {
        let a = try #require(store.addGroup(named: "A"))
        let b = try #require(store.addGroup(named: "B"))
        let c = try #require(store.addGroup(named: "C"))
        store.moveGroup(a.id, past: c.id)
        #expect(store.groups.map(\.name) == ["B", "C", "A"])
        store.moveGroup(c.id, past: b.id)
        #expect(store.groups.map(\.name) == ["C", "B", "A"])
        #expect(AppGroupStore(defaults: defaults).groups.map(\.name) == ["C", "B", "A"])
    }

    @Test func appBelongsToOneGroupAndMovesBetweenThem() throws {
        let a = try #require(store.addGroup(named: "A"))
        let b = try #require(store.addGroup(named: "B"))
        let app = runtimeApp("Notes")
        store.move(app.id, to: a)
        store.move(app.id, to: b)
        #expect(store.group(of: app.id)?.id == b.id)
        store.delete(b)
        #expect(store.group(of: app.id) == nil)
    }

    @Test func layoutPinsCoreAppsFirstAndIgnoresTheirMembership() throws {
        let chat = MiniAppDefinition(kind: "chat", name: "Chat", source: .builtIn)
        let library = MiniAppDefinition(kind: "runtimeWeb", name: "Library", source: .runtime, runtimeID: CoreMiniApps.mediaID)
        let notes = runtimeApp("Notes")
        let todo = runtimeApp("Todo")
        let group = try #require(store.addGroup(named: "Work"))
        let membership = [chat.id.uuidString: group.id, notes.id.uuidString: group.id]
        let sections = LauncherLayout.sections(apps: [notes, chat, todo, library], groups: [group], membership: membership)
        #expect(sections.map(\.kind) == [.core, .group(group.id), .other])
        #expect(sections[0].apps.map(\.name) == ["Chat", "Library"])
        #expect(sections[1].apps.map(\.name) == ["Notes"])
        #expect(sections[2].apps.map(\.name) == ["Todo"])
    }

    @Test func layoutKeepsEmptyGroupsExceptWhileSearching() throws {
        let group = try #require(store.addGroup(named: "Empty"))
        let notes = runtimeApp("Notes")
        #expect(LauncherLayout.sections(apps: [notes], groups: [group], membership: [:]).map(\.kind) == [.group(group.id), .other])
        #expect(LauncherLayout.sections(apps: [notes], groups: [group], membership: [:], search: "note").map(\.kind) == [.other])
    }

    @Test func orphanedMembershipFallsBackToOther() {
        let notes = runtimeApp("Notes")
        let sections = LauncherLayout.sections(apps: [notes], groups: [], membership: [notes.id.uuidString: UUID()])
        #expect(sections.map(\.kind) == [.other])
    }

    @Test func coreAppsAreNotDeletable() {
        #expect(MiniAppDefinition(kind: "chat", name: "Chat", source: .builtIn).isCoreApp)
        #expect(MiniAppDefinition(kind: "runtimeWeb", name: "L", source: .runtime, runtimeID: CoreMiniApps.mediaID).isCoreApp)
        #expect(!runtimeApp("Notes").isCoreApp)
    }

    @Test func movingAppInsideGroupReordersAndPersists() throws {
        let group = try #require(store.addGroup(named: "Work"))
        let a = runtimeApp("A"), b = runtimeApp("B"), c = runtimeApp("C")
        for app in [a, b, c] { store.move(app.id, to: group) }
        store.moveApp(c.id, before: a.id, in: group.id, siblings: [a.id, b.id, c.id])
        func names(_ s: AppGroupStore) -> [String] {
            LauncherLayout.sections(apps: [a, b, c], groups: s.groups, membership: s.membership, order: s.order)[0].apps.map(\.name)
        }
        #expect(names(store) == ["C", "A", "B"])
        #expect(names(AppGroupStore(defaults: defaults)) == ["C", "A", "B"])
        store.moveApp(a.id, before: b.id, in: group.id, siblings: [c.id, a.id, b.id])
        #expect(names(store) == ["C", "A", "B"])
        store.moveApp(b.id, before: c.id, in: group.id, siblings: [c.id, a.id, b.id])
        #expect(names(store) == ["B", "C", "A"])
    }

    @Test func droppingOnAppInAnotherSectionMovesItThere() throws {
        let group = try #require(store.addGroup(named: "Work"))
        let a = runtimeApp("A"), b = runtimeApp("B"), loose = runtimeApp("Loose")
        store.move(a.id, to: group)
        store.move(b.id, to: group)
        store.moveApp(loose.id, before: b.id, in: group.id, siblings: [a.id, b.id])
        let sections = LauncherLayout.sections(apps: [a, b, loose], groups: store.groups, membership: store.membership, order: store.order)
        #expect(sections[0].apps.map(\.name) == ["A", "Loose", "B"])
        store.moveApp(loose.id, before: a.id, in: nil, siblings: [a.id])
        #expect(store.group(of: loose.id) == nil)
    }

    @Test func coreAppsIgnoreSavedOrder() {
        let chat = MiniAppDefinition(kind: "chat", name: "Chat", source: .builtIn)
        let library = MiniAppDefinition(kind: "runtimeWeb", name: "Library", source: .runtime, runtimeID: CoreMiniApps.mediaID)
        let order = [library.id.uuidString, chat.id.uuidString]
        let sections = LauncherLayout.sections(apps: [chat, library], groups: [], membership: [:], order: order)
        #expect(sections[0].apps.map(\.name) == ["Chat", "Library"])
    }
}
