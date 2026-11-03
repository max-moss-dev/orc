import Foundation

/// One keyboard shortcut an app tells Orc about, so it shows in the app's tab of the Keyboard Shortcuts window.
///
///     "shortcuts": [
///       { "title": "Play / pause", "keys": ["Space"], "group": "Playback" },
///       { "title": "Search", "keys": ["⌘", "F"] }
///     ]
///
/// `keys` may also be one string such as "⌘+Shift+F"; the pieces are shown as separate keys. Orc only lists them: the app
/// handles the keys itself.
struct AppShortcut: Codable, Equatable, Sendable {
    var title: String
    var keys: [String]
    var group: String?

    init(title: String, keys: [String], group: String? = nil) {
        self.title = title
        self.keys = keys
        self.group = group
    }

    private enum CodingKeys: String, CodingKey { case title, keys, group }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        group = try? container.decodeIfPresent(String.self, forKey: .group)
        if let list = try? container.decode([String].self, forKey: .keys) {
            keys = list
        } else {
            let text = try container.decode(String.self, forKey: .keys)
            keys = text.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }

    /// Lenient: blank rows are dropped, long text is cut, at most 60 shortcuts.
    static func normalized(_ shortcuts: [AppShortcut]?) -> [AppShortcut]? {
        guard let shortcuts else { return nil }
        let cleaned = shortcuts.compactMap { item -> AppShortcut? in
            let title = String(item.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            let keys = item.keys.map { String($0.trimmingCharacters(in: .whitespaces).prefix(12)) }.filter { !$0.isEmpty }.prefix(5)
            guard !title.isEmpty, !keys.isEmpty else { return nil }
            let group = item.group.map { String($0.trimmingCharacters(in: .whitespaces).prefix(40)) }.flatMap { $0.isEmpty ? nil : $0 }
            return AppShortcut(title: title, keys: Array(keys), group: group)
        }
        return cleaned.isEmpty ? nil : Array(cleaned.prefix(60))
    }
}
