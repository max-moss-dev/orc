import Foundation

/// Things the chat composer can name with "@": a design system to build in, or a zone (device area) the app should
/// also appear in. The chosen item stays in the message as plain `@token` text, so it works for every engine.
struct ComposerMention: Identifiable, Equatable {
    enum Kind: String { case style, zone }

    let kind: Kind
    /// Text after the "@": a design system id or a zone name.
    let token: String
    let title: String
    let detail: String
    let icon: String

    var id: String { "\(kind.rawValue):\(token)" }

    static let all: [ComposerMention] = styles + zones

    static var styles: [ComposerMention] {
        [ComposerMention(kind: .style, token: "orc-kit", title: "Orc Kit",
                         detail: "Orc’s built-in components and layout patterns", icon: "paintpalette")]
    }

    /// Zones other than the app's own screen that Orc shows today, with the devices they are on.
    static var zones: [ComposerMention] {
        SurfaceZone.allCases.filter { $0 != .main }.compactMap { zone in
            let devices = DeliveryTarget.allCases.filter { zone.support(on: $0) == .supported }
            guard !devices.isEmpty else { return nil }
            return ComposerMention(kind: .zone, token: zone.rawValue, title: zone.title, detail: devices.map(\.title).joined(separator: ", "), icon: zone.icon)
        }
    }

    /// Items matching what was typed after the "@" (token or title, case-insensitive); `kind` limits to one group.
    static func matches(_ query: String, kind: Kind? = nil) -> [ComposerMention] {
        let query = query.lowercased()
        return all.filter { item in
            (kind == nil || item.kind == kind)
                && (query.isEmpty || item.token.lowercased().hasPrefix(query) || item.title.lowercased().hasPrefix(query)
                    || item.title.lowercased().contains(query))
        }
    }

    /// The "@word" the caret is at the end of, if any: the word must start the text or follow whitespace.
    static func query(in text: String, caret: Int) -> (query: String, range: NSRange)? {
        let ns = text as NSString
        let end = min(max(caret, 0), ns.length)
        var start = end
        while start > 0 {
            let char = ns.character(at: start - 1)
            if char == 0x40 { // @
                if start - 1 == 0 || CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(ns.character(at: start - 2))!) {
                    let range = NSRange(location: start - 1, length: end - start + 1)
                    return (ns.substring(with: NSRange(location: start, length: end - start)), range)
                }
                return nil
            }
            guard let scalar = UnicodeScalar(char), CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_")).contains(scalar) else { return nil }
            start -= 1
        }
        return nil
    }

    /// Zones named in a request with "@island" and the like.
    static func zones(in request: String) -> [SurfaceZone] {
        SurfaceZone.allCases.filter { $0 != .main && mentions(request, token: $0.rawValue) }
    }

    /// The design system named with "@linear" (its id), if any.
    static func style(in request: String) -> DesignSystem? {
        DesignSystem.catalog.first { mentions(request, token: $0.id) }
    }

    static func mentions(_ request: String, token: String) -> Bool {
        request.range(of: "(?:^|\\s)@\(NSRegularExpression.escapedPattern(for: token))\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Prompt text for the zones a request names; empty when it names none.
    static func zonePrompt(for request: String) -> String {
        let zones = zones(in: request)
        guard !zones.isEmpty else { return "" }
        let lines = zones.map { zone in
            "- \(zone.rawValue) (\(zone.title)): the app must declare this zone in its manifest \"surfaces\" and use it as described under the \(zone.title) capability above. Keep the app's main page as it is."
        }
        return "\n\nZONES the user asked for with @:\n" + lines.joined(separator: "\n") + "\n"
    }
}

extension SurfaceZone {
    var title: String {
        switch self {
        case .main: "App"
        case .island: "Dynamic Island"
        }
    }

    var icon: String {
        switch self {
        case .main: "macwindow"
        case .island: "capsule.fill"
        }
    }
}

extension DeliveryTarget {
    var title: String {
        switch self {
        case .mac: "Mac"
        case .web: "Web"
        case .ios: "iPhone"
        case .android: "Android"
        case .tv: "TV"
        case .windows: "Windows"
        }
    }
}
