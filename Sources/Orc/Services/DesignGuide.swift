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
        \(foundation)
        """
    }

    /// Orc's built-in style and motion, which every app builds on. Always sent with the guide (also when DESIGN.md
    /// replaces it), so apps share one look and one way of moving.
    static let foundation = """

    STYLE AND MOTION FOUNDATION (built into Orc; use it, do not reinvent it)
    The look: a desktop workspace with solid surfaces, fine separators and one accent. Use the kit’s asymmetric action buttons, labelled field wells, underlined view selectors and popover menu rows. Keep interface controls compact and give content room to breathe. Add an action tail only when it carries an icon or shortcut the action uses.
    - Styles: link <link rel="stylesheet" href="vendor/orc-kit.css"> before your own CSS (the host installs and updates it; never write it yourself). It defines the tokens (--bg, --surface, --surface-2, --surface-3, --border, --border-strong, --fg, --fg-muted, --fg-faint, --accent, --accent-hover, --accent-fg, --accent-soft, --good/--warn/--bad and their -soft, --focus, --hover, --pressed; --font, --font-display, --font-rounded, --font-mono; --text-xs…--text-3xl; --space-1…--space-7; --radius-xs…--radius-xl; --control-h; --shadow-1…3; --spring-bouncy/snappy/gentle/smooth with --dur-bouncy/…; --ease-out, --dur-fast, --dur-base), light and dark, plus a calm base (body, headings, focus ring, scrollbars) and components: ui-app, ui-page, ui-toolbar, ui-stack, ui-row, ui-spacer, ui-grid, ui-card, ui-section, ui-group with ui-list-row (is-selected), ui-button (is-primary, is-plain, is-ghost, is-destructive, is-sm, is-lg) and ui-icon-button, ui-input, ui-select, ui-textarea, ui-field with ui-label/ui-hint/ui-error-text, ui-search, ui-switch (<label class="ui-switch"><input type="checkbox"><span></span></label>), ui-segmented (set --count and --index; buttons with aria-pressed), ui-badge (is-accent/good/warn/bad), ui-dot (is-live), ui-progress (--value 0-1 on it, a span inside), ui-skeleton, ui-spinner, ui-empty, ui-callout, ui-scrim, ui-sheet with ui-sheet-actions, ui-popover with ui-menu-item, ui-toasts with ui-toast, ui-table, ui-title, ui-figure, ui-caption, ui-muted, ui-num, ui-truncate, and ui-enter / ui-enter-stagger for content present on load. Build from these; give the app its own character by overriding tokens in your :root (accent, radius, density) and adding only the CSS the app really needs. Never hard-code colours, fonts, shadows or durations that a token covers.
    - Motion: springs, like iOS and macOS. Use OrcUI.motion from vendor/orc-ui.js (also fine without Preact): enter(el) for content arriving (rises 8px, sharpens from a slight blur), exit(el) before removing something (quick, no bounce), pop(el) for popovers, menus, sheets and toasts (a small overshoot; set transform-origin to where it comes from), stagger(elements) for lists (30ms apart), number(el, value) for figures that change, flip(container, () => change()) when items reorder, to(el, from, to, {preset}) for anything else. Presets: bouncy (opening toward the user), snappy (dismissing, small changes), gentle (content), smooth (no overshoot, layout). In Preact use <${OrcUI.Presence} show=${open} kind="pop" class="ui-popover">…</> so things animate out before they unmount, and OrcUI.useEnter() for a mount animation. In CSS transitions use the spring tokens: transition: transform var(--dur-bouncy) var(--spring-bouncy).
    - Rules: open with a bounce, close without one and faster. Animate transform, opacity and filter only. Hover and press change colour, never position or size (the pointer flickers in Orc). Nothing loops forever except a live dot or a loader. Everything respects reduced motion (the kit and OrcUI.motion already do). Motion explains a change; if it would only decorate, leave it out.
    """

    /// Explicit references and enabled UI skills. Saved presets no longer change the default.
    static func extras(for settings: AppSettings, request: String = "") -> String {
        guard settings.designGuideEnabled ?? true else { return "" }
        return DesignSystem.promptSection(id: nil, request: request) + AgentSkill.promptSection(ids: settings.agentSkillIDs)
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
    - Use Orc Kit's shared controls and tokens. Give the app its own layout by choosing the right browsing unit (row, tile, preview, timeline), where actions sit, and what remains visible during editing. Use ui-workspace, ui-rail, and ui-inspector for a browsing surface with navigation and details.
    - Windows are resizable and often narrow: fluid layouts, flex or grid with gap, wrap to one column when tight, text that can outgrow its box wraps or truncates inside it, nothing scrolls the page sideways. Side padding at least 16px.
    - Order by importance: summary, then controls, then detail. Use cards only to set off one object, not for every block. Avoid centring everything, three identical feature tiles, icons in coloured circles, coloured left borders on cards, blobs, emoji as UI, purple-to-blue gradients.
    - The app is hosted inside Orc, so never draw a fake window title bar or traffic lights. Match macOS feel: compact controls (28 to 32px high), native-looking inputs, accent-color set, visible but subtle focus rings, thin scrollbars.

    Motion (springs, the way Apple's apps move)
    - Use the foundation's springs (OrcUI.motion and the --spring-* tokens), not hand-made curves. Opening and arriving overshoot a little and settle; closing is quicker and does not bounce. Content arrives with a short rise and a slight blur that sharpens; lists stagger by about 30ms for the first items only.
    - Purposeful only: feedback, continuity, loading. Hover and press feedback 120 to 180ms in colour, never position. Animate transform, opacity and filter, never width, height or top.
    - Loading uses a skeleton or a thin progress bar, not a spinner everywhere. One live indicator (a soft pulsing dot) is fine; no endless decorative loops. Respect prefers-reduced-motion. Never block interaction while something animates.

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
