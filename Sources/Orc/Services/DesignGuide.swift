import Foundation

/// The visual brief the chat agent follows when it builds or edits a mini app.
/// A file at `OrcPM/DESIGN.md` replaces the built-in text, so the owner can keep a personal style.
enum DesignGuide {
    static var overrideURL: URL {
        PersistenceStore().stateURL.deletingLastPathComponent().appendingPathComponent("DESIGN.md")
    }

    static var hasOverride: Bool { FileManager.default.fileExists(atPath: overrideURL.path) }

    static func current(overrideURL: URL = DesignGuide.overrideURL) -> String {
        guard let text = try? String(contentsOf: overrideURL, encoding: .utf8) else { return builtIn }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? builtIn : String(trimmed.prefix(maxLength))
    }

    static let maxLength = 8000

    /// Text inserted into the chat prompt; empty when the guide is switched off.
    static func promptSection(enabled: Bool, overrideURL: URL = DesignGuide.overrideURL) -> String {
        guard enabled else { return "" }
        return """

        DESIGN GUIDE for building or editing an app's look. How to apply it:
        - The user's own words win. If the request names a colour, font, animation style, density, theme or layout, do exactly that for that property, and still fill every property the user did not mention from this guide. Never ask the user to choose design details.
        - Apply a user's choice with judgement: "make it red" sets the accent and its tints, and you still keep readable contrast, a matching dark theme and calm neutrals. "No animations" means none. A user's choice never removes accessibility basics (focus, contrast, reduced motion).
        - When updating an existing app, keep its established look (read its CSS variables and components first) and change only what was asked. Restyle the whole app only when asked to redesign it.
        - Function comes before decoration: never trade features, performance or clarity for style.

        \(current(overrideURL: overrideURL))
        """
    }

    /// The design system (named in the request, else chosen in settings) and the enabled UI skills, appended after the guide. Both follow the guide's master switch.
    static func extras(for settings: AppSettings, request: String = "") -> String {
        guard settings.designGuideEnabled ?? true else { return "" }
        return DesignSystem.promptSection(id: settings.designSystemID, request: request) + AgentSkill.promptSection(ids: settings.agentSkillIDs)
    }

    static let builtIn = """
    Principles
    - Calm base, colour where it means something. Neutrals tinted slightly toward the accent; one accent for the primary action, selection and the key figure; separate semantic colours for good, warning and critical. Colour should carry state or emphasis, not fill space.
    - Be specific to the app's subject: use its real units, terms and data shapes. A utility should look like a tool (dense, scannable, summary first), not a landing page. No hero banners, no marketing copy.
    - Restraint reads as quality: one memorable detail per app (a smooth gauge, a well-made chart, a satisfying toggle), everything else quiet.

    Tokens (define all in :root first, then redefine for dark; never hard-code colours in components)
    - Colours: --bg, --surface, --surface-2, --border, --fg, --fg-muted, --accent, --accent-fg, --good, --warn, --bad. Build the palette in HSL or oklch with consistent lightness steps. Text contrast at least 4.5:1, large text 3:1.
    - Light and dark both designed, following prefers-color-scheme; set color-scheme and give body an explicit background. Dark is not an inversion: lower saturation a little, lift surfaces with lighter fills rather than heavy shadows.
    - Spacing on a 4px scale (4, 8, 12, 16, 24, 32). Radius scale small/medium/large (for example 6, 10, 16); use different radii for different roles instead of one bubbly value everywhere. Shadows soft and layered, used only to lift floating things.
    - Type: the system stack (-apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif; ui-monospace for data and code). No remote fonts or scripts. Scale 12 / 13 / 15 / 20 / 28 with weights 400 / 500 / 600; use size and weight contrast for hierarchy. font-variant-numeric: tabular-nums wherever numbers line up. Body lines about 65 characters at most.

    Layout
    - Windows are resizable and often narrow: fluid layouts, flex or grid with gap, wrap to one column when tight, text that can outgrow its box wraps or truncates inside it, nothing scrolls the page sideways. Side padding at least 16px.
    - Order by importance: summary, then controls, then detail. Use cards only to set off one object, not for every block. Avoid centring everything, three identical feature tiles, icons in coloured circles, coloured left borders on cards, blobs, emoji as UI, purple-to-blue gradients.
    - The app is hosted inside Orc, so never draw a fake window title bar or traffic lights. Match macOS feel: compact controls (28 to 32px high), native-looking inputs, accent-color set, visible but subtle focus rings, thin scrollbars.

    Motion (nice but not overwhelming)
    - Purposeful only: feedback, continuity, loading. Hover and press 120 to 180ms; enter and exit 200 to 320ms; ease-out curves such as cubic-bezier(.2,.8,.2,1). Animate transform and opacity, never width, height or top.
    - Lists and panels may fade and rise 6 to 8px on enter, staggered by about 30ms for at most the first 6 items. Numbers and gauges may ease to their value once. Loading uses a skeleton or a thin progress indicator, not a spinner everywhere. One live indicator (a soft pulsing dot) is fine; no endless decorative loops.
    - Wrap non-essential motion in prefers-reduced-motion: reduce and turn it off there. Never block interaction while something animates.

    Stable interaction (the web view's pointer flips between arrow and hand when this is ignored)
    - Never move, scale or resize the interactive element itself on :hover or :active (no translateY lift on a card or button): its hit area shifts and the pointer flickers. Show hover with background, border, shadow or brightness, or animate an inner decoration layer that has pointer-events: none.
    - A clickable element is one target: set cursor: pointer on the whole element and never give its text or icons another cursor, so the pointer does not flip over thin glyphs.
    - When polling or refreshing data, update only what changed: keep existing DOM nodes in place, diff lists by id, set textContent only if the value differs. Do not rebuild a list or rewrite a button's label every tick under the pointer.
    - Check every querySelector result for null before using it. Show a runtime error with its real message; never blame the backend for a front-end exception.

    Components and states
    - Primary button filled with the accent, secondary subtle, destructive in --bad and always confirmed. Every control has hover, active, focus-visible, disabled. Inputs show a clear focus ring; validation text says what to fix.
    - Design the empty state (what will appear here and the one action to start), the loading state, the error state (what happened and how to fix it) and a realistic first view with example data clearly marked as examples.
    - Icons: simple inline SVG with a consistent 1.5 to 2px stroke, currentColor. Short, plain labels in the user's language; a button says exactly what it does.
    - Toasts for confirmations, inline messages for errors. Keyboard: every action reachable, Escape closes panels, aria-labels on icon-only buttons.

    Data and charts
    - Draw to scale from one source of truth; label only values the chart reaches; use theme tokens for axes and text so both themes read well. Emphasise the latest value (endpoint dot, bold number), add a faint grid and an area fill under sparklines. Colour encodes meaning (status) before decoration.

    Compatibility
    - Apps may run in Safari 16 web views (macOS 13): use progressive enhancement and avoid brand-new CSS or JS features without a fallback.
    """
}
