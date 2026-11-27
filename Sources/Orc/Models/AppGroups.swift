import Foundation

/// A named set of apps shown together in the launcher. An app is in at most one group.
struct AppGroup: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
}

/// The launcher's groups and which app sits in which. Kept in UserDefaults, so removing an app
/// or a group never touches app folders.
@MainActor
final class AppGroupStore: ObservableObject {
    static let shared = AppGroupStore()
    private static let key = "OrcAppGroups"

    private struct Saved: Codable {
        var groups: [AppGroup]
        var membership: [String: UUID]
        var order: [String]?
    }

    @Published private(set) var groups: [AppGroup]
    @Published private(set) var membership: [String: UUID]
    /// Inner order: app ids in the order the user placed them. Apps missing here keep their natural order after the placed ones.
    @Published private(set) var order: [String]

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            groups = saved.groups
            membership = saved.membership
            order = saved.order ?? []
        } else {
            groups = []
            membership = [:]
            order = []
        }
    }

    func group(of appID: UUID) -> AppGroup? {
        membership[appID.uuidString].flatMap { id in groups.first { $0.id == id } }
    }

    @discardableResult
    func addGroup(named name: String) -> AppGroup? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let existing = groups.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) { return existing }
        let group = AppGroup(name: trimmed)
        groups.append(group)
        save()
        return group
    }

    func rename(_ group: AppGroup, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = groups.firstIndex(of: group) else { return }
        groups[index].name = trimmed
        save()
    }

    func delete(_ group: AppGroup) {
        groups.removeAll { $0.id == group.id }
        membership = membership.filter { $0.value != group.id }
        save()
    }

    /// Moves past the adjacent visible group. Empty groups retain their relative order.
    func moveGroup(_ id: UUID, past neighbor: UUID) {
        guard id != neighbor, let from = groups.firstIndex(where: { $0.id == id }),
              let to = groups.firstIndex(where: { $0.id == neighbor }) else { return }
        let group = groups.remove(at: from)
        groups.insert(group, at: to)
        save()
    }

    /// Puts the app in the group, moving it out of its current one.
    func move(_ appID: UUID, to group: AppGroup) {
        guard groups.contains(where: { $0.id == group.id }) else { return }
        membership[appID.uuidString] = group.id
        save()
    }

    /// Drops the app in front of `target`, in the target's section (`group` nil means the apps in no group).
    /// `siblings` are the ids shown in that section now, in display order.
    func moveApp(_ appID: UUID, before target: UUID, in group: UUID?, siblings: [UUID]) {
        guard appID != target, siblings.contains(target) else { return }
        if let group {
            guard groups.contains(where: { $0.id == group }) else { return }
            membership[appID.uuidString] = group
        } else {
            membership[appID.uuidString] = nil
        }
        var list = siblings.filter { $0 != appID }
        list.insert(appID, at: list.firstIndex(of: target) ?? list.endIndex)
        let ids = Set(list.map(\.uuidString))
        order = order.filter { !ids.contains($0) } + list.map(\.uuidString)
        save()
    }

    func remove(_ appID: UUID) {
        membership[appID.uuidString] = nil
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Saved(groups: groups, membership: membership, order: order)) {
            defaults.set(data, forKey: Self.key)
        }
    }
}

/// One block of the launcher: the pinned core apps, a group, or the apps in no group.
struct LauncherSection: Identifiable {
    enum Kind: Equatable { case core, group(UUID), other }
    var kind: Kind
    var group: AppGroup?
    var apps: [MiniAppDefinition]

    var id: String {
        switch kind {
        case .core: "core"
        case .group(let id): id.uuidString
        case .other: "other"
        }
    }
}

enum LauncherLayout {
    /// Core apps come first and never take part in groups (whatever the saved membership says).
    /// Groups follow in their saved order, then the apps in no group. While searching, empty groups are hidden;
    /// otherwise they stay as drop targets.
    static func sections(apps: [MiniAppDefinition], groups: [AppGroup], membership: [String: UUID], order: [String] = [], search: String = "") -> [LauncherSection] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = apps.filter {
            term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) || $0.details.localizedCaseInsensitiveContains(term)
        }
        var result: [LauncherSection] = []
        let core = matching.filter(\.isCoreApp)
        if !core.isEmpty { result.append(LauncherSection(kind: .core, group: nil, apps: core)) }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        // Stable: placed apps by saved order, the rest keep their natural order after them. Core apps never reorder.
        let regular = matching.filter { !$0.isCoreApp }.enumerated()
            .sorted { (rank[$0.element.id.uuidString] ?? Int.max, $0.offset) < (rank[$1.element.id.uuidString] ?? Int.max, $1.offset) }
            .map(\.element)
        let known = Set(groups.map(\.id))
        for group in groups {
            let members = regular.filter { membership[$0.id.uuidString] == group.id }
            if !members.isEmpty || term.isEmpty { result.append(LauncherSection(kind: .group(group.id), group: group, apps: members)) }
        }
        let loose = regular.filter { membership[$0.id.uuidString].map { !known.contains($0) } ?? true }
        if !loose.isEmpty || (term.isEmpty && !groups.isEmpty) { result.append(LauncherSection(kind: .other, group: nil, apps: loose)) }
        return result
    }
}
