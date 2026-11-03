# Orc UI style

The reference for Orc's own window chrome. Follow it when adding or changing native UI; mini apps keep their own look.

## Menus (dropdowns, right-click menus)

Orc draws every menu itself. Do not use SwiftUI `Menu`, `.contextMenu` or `.popover` for menus: they spill out of
the window, show the system blue highlight and resize icons on hover.

Code: `Sources/Orc/Views/OrcMenu.swift`.

- `OptionsMenuSurface { … }`: the menu container. Background `WorkspaceChrome.menuColor` (lighter than the tab bar),
  corner radius 12 (continuous), 0.5 pt border in the text colour at 10%, soft shadow, 6 pt padding.
- `OptionsSectionTitle(title:)`: section header, 11 pt semibold, secondary colour.
- `OptionsRow(title:icon:destructive:checked:action:)`: one row, 30 pt tall, SF Symbol at 13 pt in an 18 pt column,
  title 13 pt. Hover is a grey plate (text colour at 7%, 12% pressed), radius 7. `checked` adds a trailing checkmark.
  `destructive` uses `WorkspaceChrome.destructiveColor` (warm red) for icon and title; keep it last in its section.
- `OptionsSubmenuRow(title:trailing:placement:)`: a row with a chevron that opens a submenu on hover (chat model menu: Effort).
  It opens after the pointer rests on the row for 0.3 s (a click opens it at once), so sweeping across the menu does not flash it,
  and stays open while the pointer is on the row or the submenu (0.18 s grace for the gap). The submenu's bottom edge lines up
  with the row, for menus that open upward. `SubmenuPlacement.choose` puts it beside the menu: left if the window has room
  (it may hang out of the chat sidebar over the app, so pass the room measured in window coordinates), else right; only with
  room on neither side does it cover the rows above. The sidebar's hairline sits under its content so it never cuts through.
- `OptionsPinnableRow`: a row whose action can be pinned to the toolbar. The pin shows on hover (always when pinned) at the far
  right edge, in the slot where other rows keep their shortcut; the shortcut shows there only while there is no pin.
- Between sections: `Divider()` with 6 pt vertical and 8 pt horizontal padding.
- Typical widths: 200 (right-click), 220–240 (dropdowns).

Placement and behaviour:

- Draw the menu as an overlay of the view that owns it, so it always stays inside the window.
  Dropdowns hang from their button (top bar: under the chevron, right-aligned; chat composer: opens upward above the model button).
  Right-click menus open at the pointer (`.onRightClick { point in … }` from `InteractionStyles.swift`) and are clamped to the window.
- Behind the menu, a transparent full-size layer closes it on click. Escape closes it too (`.onExitCommand`).
- Appear and disappear with a 0.12 s ease-out fade plus a 0.97 scale from the anchor corner.
- Close the menu before running an action that opens something else (sheet, popover, new tab).
- Larger content (Versions and GitHub) is not a menu but a right sidebar, like the app chat: `ResizableSidebar` in
  `OrcControls.swift`. Its left edge drags to resize (300 pt up to 60% of the window, remembered, shared by chat and versions);
  the chat and versions never show at once. Risky actions inside it confirm inline (Restore → Cancel / Restore), not with an alert.

## Mouse pointer in app pages

The pointer in an app's web view is set by `WebPointerStabilizer` (injected into every app page), not left to each app's CSS:

- Static text shows the arrow. The baseline `html { cursor: default }` lives in the `orc-pointer` CSS layer, below the app's own CSS, so an app can still set a cursor on purpose.
- Everything inside a clickable area (button, link, `role="button"`, tab, menu item, or any element whose own cursor is `pointer`) shows that area's cursor. This is an `!important` rule in the same layer, so it beats the app's own `!important` rules. Only a cursor in a `style` attribute with `!important` can still override it.
- Text inputs, textareas and `contenteditable` get the text cursor. Disabled controls get the arrow.
- Drag handles and resizers opt in with `data-cursor="grab" | "grabbing" | "move" | "ew-resize" | "ns-resize" | "crosshair" | "not-allowed" | "pointer" | "text" | "default"`.
- A hover effect that moves its own element is frozen after a few flips (no `transform`, `translate` or `scale`).
- After the page changes its DOM under a resting pointer, the host re-sends the mouse position only when the cursor under it should change. Unchanged cursors are left alone, so polling pages do not make the pointer blink.

Rules for apps (also in the chat's app-builder instructions): put `cursor` on the whole interactive element, never on its children or in style attributes. Use real buttons and links. Use `data-cursor` for drag handles. Do not move elements on hover. Update DOM in place instead of rebuilding it on a timer.

## Tab bar

- Height 44 pt (`WorkspaceChrome.toolbarHeight`), colour `WorkspaceChrome.stripColor` (#242424 dark).
- The selected tab has the colour of the app below it (reported by the page, else `WorkspaceChrome.contentColor`),
  top corners radius 12 and concave bottom corners radius 12 that blend into the content.
- Inactive tabs at 55% opacity, 85% on hover. Close buttons always visible.
- Pinned tabs: icons only (no tile) in a group `WorkspaceChrome.pinnedGroupColor`, radius 12, 0.5 pt border at 10%.
  The selected pinned tab gets the app colour at 20% plus a 1.5 pt border in the app colour.
- The content sits inset 6 pt left, right and bottom, radius 10, framed by the tab-bar colour.

## Buttons and controls

- Main action: `PrimaryButtonStyle` (solid pill in the text colour, inverted text). Never the system blue `.borderedProminent`.
- Checkboxes: `OrcCheckboxStyle` (rounded square filled with the text colour), never the system checkbox.
- Toolbar icons: `ChromeButtonStyle` (32 pt target, grey hover plate).

## Colours

- App icons: `AppTint.color(for:)`, a stable hue per app from a fixed set without purples. Tiles use the hue at 17%.
- All chrome colours live in `WorkspaceChrome` (`FloatingPanelController.swift`) with light and dark values.

## Chat reply progress

Code: `ChatResponseView`, `ChatActivityLog` and `BuildFileRow` in `Sources/Orc/Views/ChatMiniAppView.swift`.

- One loader per reply, in the "Working for …" header. Steps, files and the "Waiting for the model…" line never get their own.
- All progress sits in one panel above the reply text: the steps, then the app files being written. Nothing about progress is shown below the text.
- A step is one collapsed line: the verb plus the first line of its target or output; a click opens the full detail.
- App files show as rows (Writing / Wrote, path, size); a click opens the end of that file's code. While a file is being written the header names it.
