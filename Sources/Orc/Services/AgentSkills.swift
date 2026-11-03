import Foundation

/// A reusable piece of UI know-how the chat agent can apply when it builds or edits an app. Skills are added to the
/// prompt as text, so they work with any engine, model or provider, with no files or plugins to install.
/// Ideas follow the UI/UX skills in nextlevelbuilder/ui-ux-pro-max-skill (MIT): decide tokens first, match the style to the
/// product, finish with a checklist.
struct AgentSkill: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let summary: String
    let instructions: String

    static let maxTotalLength = 9000

    /// Skills on by default; the saved list replaces it once the user changes anything.
    static var defaultIDs: [String] { catalog.map(\.id) }

    static func enabled(_ ids: [String]?) -> [AgentSkill] {
        let wanted = Set(ids ?? defaultIDs)
        return catalog.filter { wanted.contains($0.id) }
    }

    /// Text inserted into the chat prompt; empty when no skill is on.
    static func promptSection(ids: [String]?) -> String {
        let skills = enabled(ids)
        guard !skills.isEmpty else { return "" }
        var text = """

        UI SKILLS (apply the ones that fit the task; they refine the design guide and never override the user's words):
        """
        for skill in skills {
            let entry = "\n- \(skill.name): \(skill.instructions)"
            if text.count + entry.count > maxTotalLength { break }
            text += entry
        }
        return text
    }

    static let catalog: [AgentSkill] = [
        AgentSkill(
            id: "design-process",
            name: "Design process",
            summary: "Tokens first, style matched to the product, final checklist.",
            instructions: "Before writing markup, decide the product type and audience, pick one style direction that fits it (a finance tool is calm and dense, a game is playful, a media app is image-led), then write the tokens in :root and build every component from them. Use one type pairing at most, one accent, one radius scale. Finish with a checklist: contrast 4.5:1, visible focus, hover/active/disabled states, empty/loading/error states, narrow width, dark theme, reduced motion, no console errors, no placeholder text."
        ),
        AgentSkill(
            id: "motion",
            name: "Motion and animation",
            summary: "Modern, purposeful transitions: springs, stagger, scroll reveals, number tweens.",
            instructions: "Define motion tokens: --ease-out cubic-bezier(.2,.8,.2,1), --ease-spring cubic-bezier(.34,1.56,.64,1) for small pops, --dur-fast 140ms, --dur 240ms, --dur-slow 400ms. Enter: opacity 0 and translateY(8px) to rest, children staggered with --i * 30ms for the first 6. Exit is faster than enter. Animate only transform and opacity (and filter blur 4px to 0 for soft reveals); height changes use grid-template-rows 0fr to 1fr. Reveal on scroll with IntersectionObserver adding a class once. Tween numbers with requestAnimationFrame and an easeOutCubic over 600ms, only when the value changes. Shared-element feel: FLIP (measure, invert with transform, play). Skeleton shimmer is a moving linear-gradient on a pseudo-element. Press feedback changes background or an inner layer, never the clickable element's own size or position. Always add @media (prefers-reduced-motion: reduce) that removes movement and keeps fades under 100ms. No decorative infinite loops; one soft live indicator is enough."
        ),
        AgentSkill(
            id: "modern-polish",
            name: "Modern UI polish",
            summary: "Layered depth, hairlines, glass, bento layouts, crisp details.",
            instructions: "Depth comes from layers: surface-1 under surface-2 with a 1px hairline border (color-mix of --fg at 8 to 12 percent) and a two-part shadow (0 1px 2px at 6 percent plus 0 8px 24px at 8 percent). Frosted panels only for floating things: backdrop-filter: blur(16px) saturate(1.4) over a translucent surface, with a solid fallback. Gradients are subtle: same hue, 4 to 8 percent lightness shift, or a faint radial glow behind the key figure. Use bento grids (CSS grid, mixed spans, gap 12 to 16) for dashboards, one tile bigger than the rest. Inset highlight (inset 0 1px 0 rgba(255,255,255,.06)) on dark buttons. Tight tracking on large headings (-0.02em), tabular-nums on figures, 1.5px icon strokes, concentric radii (inner radius = outer radius minus padding). Focus ring: 2px accent outline with 2px offset."
        ),
        AgentSkill(
            id: "responsive",
            name: "Responsive layout",
            summary: "Fluid grids and type that work in narrow resizable windows.",
            instructions: "Design from 320px up. Use grid with repeat(auto-fit, minmax(min(100%, 220px), 1fr)), flex-wrap with gap, clamp() for type and padding (for example font-size: clamp(15px, 1.2vw + 12px, 20px)), min-width: 0 on flex and grid children so text can truncate, and max-width in ch for text. Sidebars collapse to a top bar or sheet under 640px. Tables become stacked rows or scroll inside their own container. Hit targets 32px minimum on desktop, 44px on touch. Container queries are fine only where the target web view supports them; otherwise use media queries. Never scroll the page sideways."
        ),
        AgentSkill(
            id: "accessibility",
            name: "Accessibility",
            summary: "Contrast, focus, keyboard, labels, reduced motion.",
            instructions: "Use semantic elements (button, nav, main, label, table) before ARIA. Every input has a label; icon-only buttons have aria-label; state changes announced with aria-live polite. Contrast 4.5:1 for text and 3:1 for UI borders and focus rings, in both themes. Keyboard reaches everything in a logical order, Escape closes layers, focus is trapped in dialogs and restored on close, :focus-visible is always styled. Never rely on colour alone (add an icon or text for status). Respect prefers-reduced-motion and prefers-color-scheme. Text can zoom to 200 percent without clipping."
        ),
        AgentSkill(
            id: "ux-states",
            name: "States and microcopy",
            summary: "Empty, loading, error, forms, toasts, undo.",
            instructions: "Every list and view has an empty state (what goes here plus one action), a loading state (skeleton matching the final layout, never a blank screen), and an error state (what happened, how to fix, a retry button). Forms validate on blur, show the fix next to the field, keep the user's input on error, and disable submit only while sending. Destructive actions offer undo through a toast for 6 seconds instead of a confirm dialog when they are reversible, and a confirm naming the object when they are not. Buttons are verbs naming the result (Save changes, Add track). Show example data clearly marked as an example. Keep copy short, plain and in the user's language."
        ),
        AgentSkill(
            id: "data-viz",
            name: "Charts and data",
            summary: "Honest, legible charts and dense tables.",
            instructions: "Pick the chart from the question: trend is a line or area, comparison a bar, share a stacked bar (avoid pies over 4 slices), distribution a histogram. Start bars at zero, label directly instead of legends when possible, emphasise the latest or selected value, mute everything else. One colour per meaning, a sequential ramp for magnitude, colour-blind safe pairs. Inline SVG with viewBox, theme-token strokes and a faint grid; tooltips follow keyboard focus too. Tables: right-align numbers, tabular-nums, sticky header, sortable columns marked with an icon, row hover as background only, zebra optional."
        ),
        AgentSkill(
            id: "interaction-patterns",
            name: "Interaction patterns",
            summary: "Command palette, shortcuts, drag and drop, optimistic updates.",
            instructions: "Add depth where the app earns it: a command palette on Cmd+K for apps with many actions, visible keyboard hints on menu items, inline editing (click to edit, Enter saves, Escape cancels), drag to reorder with a clear drop indicator and a keyboard alternative, optimistic updates that roll back with a toast on failure, debounced search at 150ms with the previous results kept visible, and persisted view state (sort, filter, selected tab) through window.orc app state. Keep one primary action per screen."
        )
    ]
}
