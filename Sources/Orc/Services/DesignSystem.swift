import Foundation

/// A named visual language the chat agent can build an app in: colour tokens, type scale, radii and the rules that keep it
/// recognisable. The catalog is condensed from VoltAgent/awesome-design-md (MIT) by `script/sync_design_systems.py`.
/// It is plain prompt text, so it works the same for every engine and model.
struct DesignSystem: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    /// One line shown in settings.
    let mood: String
    let body: String

    static let maxLength = 4000

    static func find(_ id: String?) -> DesignSystem? {
        guard let id, !id.isEmpty else { return nil }
        return catalog.first { $0.id == id }
    }

    /// The system a request asks for by name ("rebuild this in the Notion design system", "like Linear", "Stripe style").
    /// Needs a design word or a "like / in / as" cue next to the name so a stray mention (the Claude engine) does not match.
    static func named(in request: String) -> DesignSystem? {
        if let mentioned = ComposerMention.style(in: request) { return mentioned }
        let words = "design system|design language|design|style|look|theme|aesthetic|ui"
        let cues = "in|like|as|style of|inspired by|based on|using|with|to"
        for system in catalog {
            let name = NSRegularExpression.escapedPattern(for: system.name)
            let pattern = "\\b(?:\(cues))\\s+(?:the\\s+)?\(name)(?:'s)?\\b|\\b\(name)(?:'s)?\\s+(?:\(words))\\b"
            if request.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil { return system }
        }
        return nil
    }

    /// Text inserted into the chat prompt. Empty when no system is chosen, so the built-in guide alone decides.
    static func promptSection(id: String?, request: String = "") -> String {
        guard let system = named(in: request) ?? find(id) else { return "" }
        return """

        DESIGN SYSTEM to use: \(system.name). Build the app's colours, type scale, radii, spacing and component feel from it, mapped onto the guide's tokens (--bg, --surface, --accent and so on), and keep both a light and a dark theme (derive the missing one from the same palette). Reproduce the look, not the brand: no logos, product names or copied copy. Brand fonts are not installed, so use the system stack with the same sizes, weights and tracking. Where it conflicts with the user's own words, the user wins; where it conflicts with accessibility, contrast or reduced motion, accessibility wins.
        \(String(system.body.prefix(maxLength)))
        """
    }
}
