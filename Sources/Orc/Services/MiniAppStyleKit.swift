import Foundation

/// Orc's style kit for chat-built apps: design tokens (colour, type, spacing, radius, elevation, motion), a calm base
/// and ready components, in the spirit of Apple's apps (system type, clear hierarchy, solid surfaces, hairlines,
/// springy motion) without translucent glass. New Orc-generated apps receive it as `vendor/orc-kit.css`.
enum MiniAppStyleKit {
    static let path = "vendor/orc-kit.css"

    static func hasLink(in html: String) -> Bool {
        let kitLink = #"<link\b[^>]*\bhref\s*=\s*["']?(?:\./)?vendor/orc-kit\.css(?=["'\s/>])"#
        return html.range(of: kitLink, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func defaultHTML(_ html: String) -> String {
        guard !hasLink(in: html) else { return html }
        let link = "<link rel=\"stylesheet\" href=\"\(path)\">"
        if let head = html.range(of: #"<head(?:\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]) {
            // Load the kit before the app's own styles.
            return html.replacingCharacters(in: head.upperBound..<head.upperBound, with: "\n\(link)")
        }
        if let htmlTag = html.range(of: #"<html(?:\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]) {
            return html.replacingCharacters(in: htmlTag.upperBound..<htmlTag.upperBound, with: "\n<head>\(link)</head>")
        }
        if let doctype = html.range(of: #"<!doctype\s+html\s*>"#, options: [.regularExpression, .caseInsensitive]) {
            return html.replacingCharacters(in: doctype.upperBound..<doctype.upperBound, with: "\n\(link)\n")
        }
        return "\(link)\n\(html)"
    }

    static func isReferenced(html: String, files: [String: String]) -> Bool {
        html.contains(path) || files.values.contains { $0.contains(path) }
    }

    static let source = #"""
/* Orc kit: tokens, base and components for Orc apps. Override the tokens in your own :root, never edit this file. */
:root {
  color-scheme: light dark;

  /* Colour: calm neutrals, one accent, semantic colours. Light first; dark below. */
  --bg: #f1f1e9;
  --surface: #fffff8;
  --surface-2: #e9eae0;
  --surface-3: #dfe2d4;
  --border: rgba(0, 0, 0, 0.1);
  --border-strong: rgba(0, 0, 0, 0.18);
  --fg: #20231c;
  --fg-muted: #5e6355;
  --fg-faint: #6d7364;
  --accent: #384917;
  --accent-hover: #485d20;
  --accent-fg: #fffff8;
  --accent-soft: #465a201f;
  --good: #248a3d;
  --warn: #b25000;
  --bad: #d70015;
  --good-soft: rgba(36, 138, 61, 0.12);
  --warn-soft: rgba(178, 80, 0, 0.12);
  --bad-soft: rgba(215, 0, 21, 0.1);
  --focus: #495f265e;
  --hover: rgba(0, 0, 0, 0.045);
  --pressed: rgba(0, 0, 0, 0.08);
  --scrim: rgba(0, 0, 0, 0.32);

  /* Type: the system face, a short scale, size and weight for hierarchy. */
  --font: -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
  --font-display: -apple-system, BlinkMacSystemFont, "SF Pro Display", system-ui, sans-serif;
  --font-rounded: ui-rounded, "SF Pro Rounded", -apple-system, system-ui, sans-serif;
  --font-mono: ui-monospace, "SF Mono", Menlo, monospace;
  --text-xs: 11px;
  --text-sm: 12px;
  --text-md: 13px;
  --text-lg: 15px;
  --text-xl: 20px;
  --text-2xl: 28px;
  --text-3xl: 40px;

  /* Space on a 4 px grid; radius by role. */
  --space-1: 4px;
  --space-2: 8px;
  --space-3: 12px;
  --space-4: 16px;
  --space-5: 24px;
  --space-6: 32px;
  --space-7: 48px;
  --radius-xs: 4px;
  --radius-sm: 6px;
  --radius-md: 10px;
  --radius-lg: 14px;
  --radius-xl: 20px;
  --radius-full: 999px;
  --control-h: 34px;
  --control-shape: 3px 13px 3px 3px;
  --control-line: color-mix(in srgb, var(--fg) 24%, transparent);
  --control-h-sm: 24px;
  --control-h-lg: 36px;

  /* Elevation: soft, layered, only for things that float. */
  --shadow-1: 0 1px 2px rgba(0, 0, 0, 0.06), 0 1px 1px rgba(0, 0, 0, 0.04);
  --shadow-2: 0 4px 12px rgba(0, 0, 0, 0.08), 0 1px 3px rgba(0, 0, 0, 0.06);
  --shadow-3: 0 18px 48px rgba(0, 0, 0, 0.16), 0 4px 12px rgba(0, 0, 0, 0.08);

  /* Motion: Apple-style springs. Durations go with their curve. */
  --ease-out: cubic-bezier(0.22, 1, 0.36, 1);
  --ease-in: cubic-bezier(0.4, 0, 1, 1);
  --ease-in-out: cubic-bezier(0.65, 0, 0.35, 1);
  --spring-bouncy: var(--ease-out);
  --spring-snappy: var(--ease-out);
  --spring-gentle: var(--ease-out);
  --spring-smooth: var(--ease-out);
  --dur-bouncy: 520ms;
  --dur-snappy: 360ms;
  --dur-gentle: 480ms;
  --dur-smooth: 460ms;
  --dur-fast: 140ms;
  --dur-base: 220ms;
}

/* Real spring curves where the web view supports linear() (Safari 17.2 and later); ease-out before that. */
@supports (transition-timing-function: linear(0, 1)) {
  :root {
    --spring-bouncy: linear(0, 0.086, 0.269, 0.477, 0.665, 0.815, 0.922, 0.99, 1.027, 1.043, 1.044, 1.039, 1.03, 1.02, 1.013, 1.006, 1.002, 1, 0.998, 1);
    --spring-snappy: linear(0, 0.053, 0.168, 0.307, 0.446, 0.573, 0.681, 0.769, 0.838, 0.89, 0.929, 0.956, 0.975, 0.988, 0.996, 1, 1.003, 1.004, 1.003, 1.002, 1);
    --spring-gentle: linear(0, 0.106, 0.315, 0.53, 0.708, 0.838, 0.923, 0.974, 1, 1.011, 1.014, 1.013, 1.01, 1.007, 1.004, 1.002, 1.001, 1);
    --spring-smooth: linear(0, 0.033, 0.109, 0.205, 0.306, 0.405, 0.496, 0.578, 0.649, 0.711, 0.763, 0.806, 0.843, 0.873, 0.897, 0.917, 0.934, 0.947, 0.958, 0.966, 0.973, 0.979, 0.983, 0.987, 0.989, 0.992, 0.995, 0.997, 0.998, 1);
    --dur-bouncy: 620ms;
    --dur-snappy: 420ms;
    --dur-gentle: 560ms;
    --dur-smooth: 550ms;
  }
}

@media (prefers-color-scheme: dark) {
  :root {
    --bg: #171a16;
    --surface: #20241d;
    --surface-2: #282e24;
    --surface-3: #343c2e;
    --border: rgba(255, 255, 255, 0.1);
    --border-strong: rgba(255, 255, 255, 0.18);
    --fg: #f1f1e9;
    --fg-muted: #6d7364;
    --fg-faint: #5e6355;
    --accent: #c8ef78;
    --accent-hover: #defaab;
    --accent-fg: #1b2410;
    --accent-soft: #c8ef781e;
    --good: #30d158;
    --warn: #ff9f0a;
    --bad: #ff453a;
    --good-soft: rgba(48, 209, 88, 0.16);
    --warn-soft: rgba(255, 159, 10, 0.16);
    --bad-soft: rgba(255, 69, 58, 0.16);
    --focus: #c8ef788b;
    --hover: rgba(255, 255, 255, 0.06);
    --pressed: rgba(255, 255, 255, 0.1);
    --scrim: rgba(0, 0, 0, 0.5);
    --shadow-1: 0 1px 2px rgba(0, 0, 0, 0.4);
    --shadow-2: 0 6px 16px rgba(0, 0, 0, 0.35), 0 1px 3px rgba(0, 0, 0, 0.3);
    --shadow-3: 0 22px 56px rgba(0, 0, 0, 0.5), 0 4px 14px rgba(0, 0, 0, 0.35);
  }
}

@media (prefers-reduced-motion: reduce) {
  :root { --dur-bouncy: 1ms; --dur-snappy: 1ms; --dur-gentle: 1ms; --dur-smooth: 1ms; --dur-fast: 1ms; --dur-base: 1ms; }
}

/* Base */
*, *::before, *::after { box-sizing: border-box; }
html { -webkit-text-size-adjust: 100%; }
body {
  margin: 0;
  background: var(--bg);
  color: var(--fg);
  font: 400 var(--text-md) / 1.4 var(--font);
  letter-spacing: -0.003em;
  -webkit-font-smoothing: antialiased;
}
h1, h2, h3, h4 { margin: 0; font-family: var(--font-display); color: var(--fg); }
h1 { font-size: var(--text-2xl); font-weight: 700; letter-spacing: -0.022em; line-height: 1.15; }
h2 { font-size: var(--text-xl); font-weight: 600; letter-spacing: -0.016em; line-height: 1.2; }
h3 { font-size: var(--text-lg); font-weight: 600; letter-spacing: -0.008em; }
h4 { font-size: var(--text-sm); font-weight: 600; text-transform: uppercase; letter-spacing: 0.04em; color: var(--fg-muted); }
p { margin: 0; }
a { color: var(--accent); text-decoration: none; }
a:hover { text-decoration: underline; }
code, kbd, pre { font-family: var(--font-mono); font-size: 0.92em; }
kbd { padding: 1px 5px; border: 1px solid var(--border-strong); border-bottom-width: 2px; border-radius: var(--radius-xs); background: var(--surface); }
::selection { background: var(--accent-soft); }
:focus-visible { outline: 3px solid var(--focus); outline-offset: 1px; }
::-webkit-scrollbar { width: 10px; height: 10px; }
::-webkit-scrollbar-thumb { background: var(--border-strong); border-radius: 10px; border: 3px solid transparent; background-clip: content-box; }
::-webkit-scrollbar-track { background: transparent; }
hr { border: 0; border-top: 1px solid var(--border); margin: var(--space-4) 0; }

/* Text helpers */
.ui-muted { color: var(--fg-muted); }
.ui-faint { color: var(--fg-faint); }
.ui-num { font-variant-numeric: tabular-nums; }
.ui-mono { font-family: var(--font-mono); }
.ui-rounded { font-family: var(--font-rounded); }
.ui-title { font: 700 var(--text-2xl) / 1.15 var(--font-display); letter-spacing: -0.022em; }
.ui-figure { font: 600 var(--text-3xl) / 1 var(--font-rounded); letter-spacing: -0.02em; font-variant-numeric: tabular-nums; }
.ui-caption { font-size: var(--text-sm); color: var(--fg-muted); }
.ui-truncate { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0; }

/* Layout */
.ui-app { min-height: 100vh; display: flex; flex-direction: column; }
.ui-page { width: 100%; max-width: 980px; margin: 0 auto; padding: var(--space-5) var(--space-4) var(--space-6); display: grid; gap: var(--space-5); }
.ui-stack { display: grid; gap: var(--space-3); }
.ui-row { display: flex; align-items: center; gap: var(--space-2); min-width: 0; }
.ui-spacer { flex: 1; }
.ui-grid { display: grid; gap: var(--space-3); grid-template-columns: repeat(auto-fill, minmax(220px, 1fr)); }
.ui-toolbar {
  position: sticky; top: 0; z-index: 10; display: flex; align-items: center; gap: var(--space-2);
  min-height: 44px; padding: var(--space-2) var(--space-4); background: var(--bg); border-bottom: 1px solid var(--border);
}
.ui-workspace { display: grid; grid-template-columns: var(--rail-width, 196px) minmax(0, 1fr); min-height: 0; }
.ui-rail { background: var(--surface-2); border-inline-end: 1px solid var(--border); min-width: 0; }
.ui-inspector { background: var(--surface); border-inline-start: 1px solid var(--border); min-width: 0; }

/* Surfaces */
.ui-card { background: var(--surface); border: 1px solid var(--border); border-radius: var(--radius-lg); padding: var(--space-4); box-shadow: var(--shadow-1); }
.ui-section { display: grid; gap: var(--space-2); }
.ui-section > h4 { padding: 0 var(--space-1); }
.ui-group { background: var(--surface); border: 1px solid var(--border); border-radius: var(--radius-md); overflow: hidden; }
.ui-group > .ui-list-row + .ui-list-row { border-top: 1px solid var(--border); }
.ui-list-row {
  display: flex; align-items: center; gap: var(--space-3); min-height: 40px; padding: var(--space-2) var(--space-3);
  transition: background-color var(--dur-fast) var(--ease-out);
}
button.ui-list-row, a.ui-list-row, .ui-list-row[role="button"] { width: 100%; border: 0; background: transparent; text-align: left; color: inherit; font: inherit; cursor: pointer; }
.ui-list-row:is(button, a, [role="button"]):hover { background: var(--hover); }
.ui-list-row.is-selected { background: var(--accent-soft); }

/* Actions: a distinct cut corner, with an optional attached icon or shortcut compartment. */
.ui-button {
  display: inline-flex; align-items: center; justify-content: center; gap: 8px;
  height: var(--control-h); padding: 0 var(--space-3); border-radius: var(--control-shape);
  border: 1px solid var(--control-line); background: var(--surface); color: var(--fg);
  font: 650 var(--text-md) / 1 var(--font); white-space: nowrap; cursor: pointer;
  transition: background-color var(--dur-fast) var(--ease-out), border-color var(--dur-fast) var(--ease-out), box-shadow var(--dur-fast) var(--ease-out);
}
.ui-button:hover:not(:disabled) { background: var(--surface-2); border-color: var(--fg-muted); }
.ui-button:active:not(:disabled) { background: var(--surface-3); box-shadow: inset 0 2px 0 var(--control-line); }
.ui-button:disabled { opacity: .52; border-style: dashed; background: transparent; cursor: default; }
.ui-button.is-primary { background: var(--accent); border-color: var(--accent); color: var(--accent-fg); }
.ui-button.is-primary:hover:not(:disabled) { background: var(--accent-hover); border-color: var(--accent-hover); }
.ui-button.is-primary:active:not(:disabled) { box-shadow: inset 0 2px 0 rgb(0 0 0 / .32); }
.ui-button.is-plain { background: transparent; border-color: transparent; color: var(--accent); }
.ui-button.is-plain:hover:not(:disabled) { background: var(--accent-soft); border-color: transparent; }
.ui-button.is-ghost { background: transparent; border-color: transparent; }
.ui-button.is-ghost:hover:not(:disabled) { background: var(--hover); border-color: transparent; }
.ui-button.is-destructive { color: var(--bad); }
.ui-button.is-destructive.is-primary { background: var(--bad-soft); color: var(--bad); border-color: currentColor; }
.ui-button.is-destructive.is-primary:hover:not(:disabled) { background: color-mix(in srgb, var(--bad) 20%, var(--surface)); border-color: currentColor; }
.ui-button.is-sm { height: var(--control-h-sm); padding: 0 var(--space-2); font-size: var(--text-sm); }
.ui-button.is-lg { height: var(--control-h-lg); padding: 0 var(--space-4); font-size: var(--text-lg); }
.ui-icon-button { width: var(--control-h); padding: 0; }
.ui-button svg, .ui-icon { width: 16px; height: 16px; flex: none; }
.ui-action-tail {
  align-self: stretch; display: grid; place-items: center; min-width: 32px; padding-inline: 7px;
  margin-inline: 2px calc(-1 * var(--space-3)); border-inline-start: 1px solid color-mix(in srgb, currentColor 30%, transparent);
  font: 600 var(--text-xs) var(--font-mono);
}
.ui-action-tail svg { width: 13px; height: 13px; }

/* Fields and labelled wells. */
.ui-input, .ui-select, .ui-textarea {
  width: 100%; height: var(--control-h); padding: 0 10px;
  border: 1px solid transparent; border-block-end-color: var(--control-line); border-radius: 3px 10px 0 0;
  background: var(--surface-2); color: var(--fg); font: 500 var(--text-md) / 1.2 var(--font); outline: none;
  transition: border-color var(--dur-fast) var(--ease-out), box-shadow var(--dur-fast) var(--ease-out);
}
.ui-textarea { height: auto; min-height: 72px; padding: 8px 10px; line-height: 1.45; resize: vertical; }
.ui-input::placeholder, .ui-textarea::placeholder { color: var(--fg-faint); }
.ui-input:focus, .ui-select:focus, .ui-textarea:focus { border-block-end-color: var(--accent); box-shadow: inset 0 -2px var(--accent); }
.ui-input[aria-invalid="true"] { border-block-end-color: var(--bad); }
.ui-field { display: grid; gap: 6px; }
.ui-field > label, .ui-label { font-size: var(--text-sm); font-weight: 600; color: var(--fg-muted); }
.ui-hint { font-size: var(--text-sm); color: var(--fg-muted); }
.ui-error-text { font-size: var(--text-sm); color: var(--bad); }
.ui-entry {
  display: grid; gap: 3px; padding: 7px 10px; min-width: 0; border-radius: 3px 10px 0 0;
  background: var(--surface-2); border-block-end: 1px solid var(--control-line);
}
.ui-entry > .ui-label { font: 600 var(--text-xs) var(--font-mono); text-transform: uppercase; letter-spacing: .04em; }
.ui-entry :is(.ui-input, .ui-textarea) { border: 0; background: transparent; border-radius: 0; box-shadow: none; padding: 0; }
.ui-entry .ui-input { height: 24px; }
.ui-entry .ui-textarea { min-height: 40px; }
.ui-entry:focus-within { border-color: var(--accent); box-shadow: inset 0 -2px var(--accent); }
.ui-entry:has([aria-invalid="true"]) { border-color: var(--bad); }
.ui-search { position: relative; }
.ui-search .ui-input { padding-left: 28px; }
.ui-search::before { content: ""; position: absolute; left: 10px; top: 50%; width: 10px; height: 10px; margin-top: -7px; border: 1.6px solid var(--fg-muted); border-radius: 50%; pointer-events: none; }
.ui-search::after { content: ""; position: absolute; left: 20px; top: 50%; width: 5px; height: 1.6px; margin-top: 3px; background: var(--fg-muted); transform: rotate(45deg); pointer-events: none; }

/* Switch: a rectangular track with a visible position and state marker. */
.ui-switch { position: relative; display: inline-block; width: 46px; height: 26px; flex: none; cursor: pointer; }
.ui-switch input { position: absolute; inset: 0; opacity: 0; margin: 0; cursor: pointer; }
.ui-switch span { position: absolute; inset: 0; border: 1px solid var(--control-line); border-radius: var(--control-shape); background: var(--surface-3); pointer-events: none; }
.ui-switch span::after {
  content: "–"; position: absolute; top: 3px; left: 3px; width: 18px; height: 18px; border-radius: 2px;
  display: grid; place-items: center; background: var(--surface); color: var(--fg); font: 700 11px var(--font-mono);
  transition: transform var(--dur-snappy) var(--spring-snappy);
}
.ui-switch input:checked + span { background: var(--accent); border-color: var(--accent); }
.ui-switch input:checked + span::after { content: "✓"; transform: translateX(20px); }
.ui-switch input:focus-visible + span { outline: 2px solid var(--accent); outline-offset: 2px; }

/* View selector: a rail underneath the labels moves with the current view. */
.ui-segmented { position: relative; display: inline-grid; grid-auto-flow: column; grid-auto-columns: 1fr; border-block-end: 1px solid var(--control-line); }
.ui-segmented::before {
  content: ""; position: absolute; bottom: -1px; left: 0; height: 3px; width: calc(100% / var(--count, 2));
  background: var(--accent); transform: translateX(calc(100% * var(--index, 0)));
  transition: transform var(--dur-snappy) var(--spring-snappy); pointer-events: none;
}
.ui-segmented > button { height: var(--control-h); padding: 0 var(--space-3); border: 0; background: transparent; color: var(--fg-muted); font: 600 var(--text-sm) var(--font); cursor: pointer; }
.ui-segmented > button:hover { background: var(--hover); }
.ui-segmented > button[aria-pressed="true"] { color: var(--accent); }

/* Badges, tags, status */
.ui-badge { justify-self: start; width: fit-content; display: inline-flex; align-items: center; gap: 4px; height: 20px; padding: 0 7px; border-radius: var(--radius-full); background: var(--surface-3); color: var(--fg-muted); font: 600 var(--text-xs) / 1 var(--font); white-space: nowrap; }
.ui-badge.is-accent { background: var(--accent-soft); color: var(--accent); }
.ui-badge.is-good { background: var(--good-soft); color: var(--good); }
.ui-badge.is-warn { background: var(--warn-soft); color: var(--warn); }
.ui-badge.is-bad { background: var(--bad-soft); color: var(--bad); }
.ui-dot { width: 8px; height: 8px; border-radius: 50%; background: var(--good); flex: none; }
.ui-dot.is-live { animation: ui-pulse 2s var(--ease-in-out) infinite; }
@keyframes ui-pulse { 0%, 100% { box-shadow: 0 0 0 0 var(--good-soft); } 50% { box-shadow: 0 0 0 5px var(--good-soft); } }

/* Progress and loading */
.ui-progress { height: 6px; border-radius: var(--radius-full); background: var(--surface-3); overflow: hidden; }
.ui-progress > span { display: block; height: 100%; width: calc(var(--value, 0) * 100%); border-radius: inherit; background: var(--accent); transition: width var(--dur-smooth) var(--spring-smooth); }
.ui-skeleton { border-radius: var(--radius-sm); background: linear-gradient(90deg, var(--surface-2) 25%, var(--surface-3) 50%, var(--surface-2) 75%); background-size: 200% 100%; animation: ui-shimmer 1.4s linear infinite; }
@keyframes ui-shimmer { from { background-position: 200% 0; } to { background-position: -200% 0; } }
.ui-spinner { width: 16px; height: 16px; border-radius: 50%; border: 2px solid var(--surface-3); border-top-color: var(--fg-muted); animation: ui-spin 0.8s linear infinite; }
@keyframes ui-spin { to { transform: rotate(360deg); } }

/* Empty, error */
.ui-empty { display: grid; justify-items: center; gap: var(--space-2); padding: var(--space-7) var(--space-4); text-align: center; color: var(--fg-muted); }
.ui-empty > strong { color: var(--fg); font-size: var(--text-lg); font-weight: 600; }
.ui-callout { display: flex; gap: var(--space-2); padding: var(--space-3); border-radius: var(--radius-md); background: var(--surface-2); }
.ui-callout.is-bad { background: var(--bad-soft); color: var(--bad); }
.ui-callout.is-warn { background: var(--warn-soft); color: var(--warn); }

/* Floating layers. Pair with OrcUI.motion (enter/exit or Presence) for the spring in and the quick way out. */
.ui-scrim { position: fixed; inset: 0; z-index: 90; background: var(--scrim); }
.ui-sheet {
  position: fixed; z-index: 100; left: 0; right: 0; top: 12vh; margin: 0 auto; width: min(460px, calc(100vw - 32px));
  max-height: 76vh; overflow: auto; padding: var(--space-5); border-radius: var(--radius-xl);
  background: var(--surface); border: 1px solid var(--border); box-shadow: var(--shadow-3);
}
.ui-sheet > h2 { margin-bottom: var(--space-3); }
.ui-sheet-actions { display: flex; justify-content: flex-end; gap: var(--space-2); margin-top: var(--space-5); }
.ui-popover { position: absolute; z-index: 80; min-width: 200px; padding: var(--space-1); border-radius: var(--control-shape); background: var(--surface); border: 1px solid var(--control-line); box-shadow: var(--shadow-3); transform-origin: top center; }
.ui-menu-item { display: flex; align-items: center; gap: var(--space-2); width: 100%; height: 28px; padding: 0 var(--space-2); border: 0; border-radius: var(--radius-xs); background: transparent; color: var(--fg); font: inherit; text-align: left; cursor: pointer; }
.ui-menu-item:is(:hover, :focus-visible) { background: var(--accent-soft); color: var(--accent); }
.ui-menu-item.is-destructive { color: var(--bad); }
.ui-menu-item.is-destructive:is(:hover, :focus-visible) { background: var(--bad-soft); color: var(--bad); }
.ui-toasts { position: fixed; z-index: 120; left: 0; right: 0; bottom: var(--space-5); display: grid; gap: var(--space-2); justify-items: center; pointer-events: none; }
.ui-toast { pointer-events: auto; display: flex; align-items: center; gap: var(--space-2); padding: 10px 14px; border-radius: var(--radius-full); background: var(--fg); color: var(--bg); font-weight: 500; box-shadow: var(--shadow-2); }

/* Tables */
.ui-table { width: 100%; border-collapse: collapse; font-variant-numeric: tabular-nums; }
.ui-table th { text-align: left; font-size: var(--text-xs); font-weight: 600; color: var(--fg-muted); text-transform: uppercase; letter-spacing: 0.04em; padding: var(--space-2) var(--space-3); border-bottom: 1px solid var(--border); }
.ui-table td { padding: var(--space-2) var(--space-3); border-bottom: 1px solid var(--border); }
.ui-table tr:hover td { background: var(--hover); }

/* CSS-only entrance for content that is simply there on load; JS motion covers the rest. */
.ui-enter { animation: ui-enter var(--dur-gentle) var(--spring-gentle) both; }
.ui-enter-stagger > * { animation: ui-enter var(--dur-gentle) var(--spring-gentle) both; }
.ui-enter-stagger > :nth-child(2) { animation-delay: 30ms; }
.ui-enter-stagger > :nth-child(3) { animation-delay: 60ms; }
.ui-enter-stagger > :nth-child(4) { animation-delay: 90ms; }
.ui-enter-stagger > :nth-child(5) { animation-delay: 120ms; }
.ui-enter-stagger > :nth-child(n+6) { animation-delay: 150ms; }
@keyframes ui-enter { from { opacity: 0; transform: translateY(8px) scale(0.985); filter: blur(4px); } to { opacity: 1; transform: none; filter: none; } }
"""#
}
