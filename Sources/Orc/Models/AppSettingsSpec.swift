import Foundation

/// A value of one app setting: a switch, a number or text (a choice stores the chosen option's value as text).
enum AppSettingValue: Codable, Equatable, Sendable {
    case bool(Bool)
    case number(Double)
    case string(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else { self = .string(try container.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        }
    }

    /// The value as JSON-compatible data for the page.
    var json: Any {
        switch self {
        case .bool(let value): value
        case .number(let value): value
        case .string(let value): value
        }
    }

    init?(json: Any) {
        if let value = json as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() { self = .bool(value.boolValue) }
        else if let value = json as? NSNumber { self = .number(value.doubleValue) }
        else if let value = json as? String { self = .string(value) }
        else { return nil }
    }
}

/// One setting an app declares, so it shows in the app's page of Orc's Settings and the app can read it.
///
///     "settings": [
///       { "id": "sound", "title": "Play a sound", "type": "toggle", "default": true },
///       { "id": "theme", "title": "Theme", "type": "choice", "default": "dark",
///         "options": [{ "value": "dark", "title": "Dark" }, { "value": "light", "title": "Light" }] },
///       { "id": "limit", "title": "Daily limit", "type": "number", "min": 1, "max": 12, "step": 1, "default": 8 },
///       { "id": "name", "title": "Display name", "type": "text", "default": "" }
///     ]
///
/// Orc keeps the values; the page reads them with `orc.settings` and hears changes with `orc.settings.on`.
struct AppSettingSpec: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable { case toggle, choice, text, number }

    struct Option: Codable, Equatable, Sendable, Identifiable {
        var value: String
        var title: String
        var id: String { value }
    }

    var id: String
    var title: String
    var type: Kind
    var defaultValue: AppSettingValue
    var options: [Option]?
    var min: Double?
    var max: Double?
    var step: Double?
    var note: String?
    var group: String?

    private enum CodingKeys: String, CodingKey { case id, title, type, defaultValue = "default", options, min, max, step, note, group }

    init(id: String, title: String, type: Kind, defaultValue: AppSettingValue, options: [Option]? = nil,
         min: Double? = nil, max: Double? = nil, step: Double? = nil, note: String? = nil, group: String? = nil) {
        self.id = id; self.title = title; self.type = type; self.defaultValue = defaultValue; self.options = options
        self.min = min; self.max = max; self.step = step; self.note = note; self.group = group
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        type = try container.decode(Kind.self, forKey: .type)
        defaultValue = (try? container.decodeIfPresent(AppSettingValue.self, forKey: .defaultValue)) ?? .string("")
        options = try? container.decodeIfPresent([Option].self, forKey: .options)
        min = try? container.decodeIfPresent(Double.self, forKey: .min)
        max = try? container.decodeIfPresent(Double.self, forKey: .max)
        step = try? container.decodeIfPresent(Double.self, forKey: .step)
        note = try? container.decodeIfPresent(String.self, forKey: .note)
        group = try? container.decodeIfPresent(String.self, forKey: .group)
    }

    /// The value made valid for this setting's type; nil when it cannot be.
    func coerced(_ value: AppSettingValue) -> AppSettingValue? {
        switch (type, value) {
        case (.toggle, .bool): return value
        case (.number, .number(let number)):
            var result = number
            if let min { result = Swift.max(min, result) }
            if let max { result = Swift.min(max, result) }
            if let step, step > 0 { result = ((result - (min ?? 0)) / step).rounded() * step + (min ?? 0) }
            return .number(result)
        case (.text, .string(let text)): return .string(String(text.prefix(500)))
        case (.choice, .string(let text)): return options?.contains { $0.value == text } == true ? value : nil
        default: return nil
        }
    }

    /// Lenient: bad ids, duplicates, choices without options and blank titles are dropped, defaults are made valid, at most 40.
    static func normalized(_ specs: [AppSettingSpec]?) -> [AppSettingSpec]? {
        guard let specs else { return nil }
        var seen = Set<String>()
        let cleaned = specs.compactMap { item -> AppSettingSpec? in
            let id = item.id.trimmingCharacters(in: .whitespaces)
            let title = String(item.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            guard !title.isEmpty, id.count <= 40, !id.isEmpty, seen.insert(id).inserted,
                  id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-.".contains($0)) }) else { return nil }
            var copy = item
            copy.id = id
            copy.title = title
            copy.note = item.note.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)) }.flatMap { $0.isEmpty ? nil : $0 }
            copy.group = item.group.map { String($0.trimmingCharacters(in: .whitespaces).prefix(40)) }.flatMap { $0.isEmpty ? nil : $0 }
            if copy.type == .choice {
                var values = Set<String>()
                copy.options = (item.options ?? []).compactMap { option in
                    let value = String(option.value.prefix(60)), title = String(option.title.trimmingCharacters(in: .whitespaces).prefix(60))
                    return !value.isEmpty && !title.isEmpty && values.insert(value).inserted ? Option(value: value, title: title) : nil
                }.prefix(20).map { $0 }
                guard (copy.options?.count ?? 0) >= 2 else { return nil }
            } else {
                copy.options = nil
            }
            if copy.type != .number { copy.min = nil; copy.max = nil; copy.step = nil }
            copy.defaultValue = copy.coerced(item.defaultValue) ?? copy.fallbackValue
            return copy
        }
        return cleaned.isEmpty ? nil : Array(cleaned.prefix(40))
    }

    var fallbackValue: AppSettingValue {
        switch type {
        case .toggle: .bool(false)
        case .number: .number(min ?? 0)
        case .text: .string("")
        case .choice: .string(options?.first?.value ?? "")
        }
    }
}
