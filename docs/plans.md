# Plans

Living list of what is planned and what is left. Tick a box when it ships and add the commit; add new items at the
end of their group. Bigger, older plans: `docs/roadmap.md` (devices), `docs/delivery.md` (phone delivery).

Status: `[ ]` planned · `[~]` started · `[x]` done.

## Surfaces and the Mac island

Spec: `docs/surfaces.md`. Shipped in `f75698d`: surfaces model, Mac island, `orc.island` API, swipe between apps.

### 1. Open the app from the island
- [~] Clicking the native card (an app without an island page, e.g. with nothing running) already opens the app in Orc.
- [x] Action option `{ id, title, icon, open: true }`: the host brings the Orc window forward and opens the app's tab,
      then sends the action to the page (so the page can also jump to the right item).
- [x] `orc.app.open()` from any page (an island page's own "Open" button).
- [ ] Light Music: "Open" action next to Previous / Play / Next.
- [x] Notes: the "Open to-do" action uses `open: true`.

### 2. Do items from the island
- [ ] Notes: island page with the current page's open to-dos: tick one, start / stop its timer. Notes has a backend,
      so the island page reads and writes through `orc.backend.fetch` and the main page picks the change up.
- [ ] Tasks: same for the task board (data now in the page's localStorage, shared by both pages of the app).
- [ ] A compact list component in the mini app UI kit for island pages (rows, checkbox, timer chip), so apps look alike.

### 3. Run without the tab open (stage 1: the process lives in a page)
Where an app's code can run: its **tab**, its **island page**, or a **hidden background page**.
- [ ] Manifest `"background": "keepAlive"` (asked once, like the backend): Orc keeps the app's main page running in a
      hidden web view when its tab is closed, so status, timers and playback go on. Light Music needs this for music
      to keep playing with the tab closed.
- [ ] Do not end island status on tab close for keep-alive apps (`SurfacePages.unregister` today ends it).
- [ ] Settings → Apps: list of apps running in the background, with a stop button and memory use.
- [ ] Notes: either keep-alive or move the timer status into an island page, so the status stays when the tab closes.

### 4. True background processes (later)
- [ ] Backend keeps running while Orc is closed: a launchd agent per app, opt-in, with logs and a stop switch.
- [ ] Scheduled jobs (`"schedule"` in the manifest: every N minutes, at a time) that run the backend without a page.
- [ ] Jobs can update the island and send notifications through a small local API, not only through a page.

### 5. Island polish
- [x] Faster, smoother open and swipe (`IslandMotion`); hover opens after 80 ms.
- [x] Swipe stops at the first and the last app (no loop).
- [x] Menu bar items under the ears: a menu in the open island lists them; picking one hides the island for 6 s so
      the item can be clicked, and clicks it when Orc has Accessibility access (which also gives real app names).
- [x] Notes island actions in English ("Stop timer", "Open to-do").
- [x] The island closes the moment the pointer leaves it (not while its covered-items menu is open).
- [x] The closed island shows the app last viewed in the open island while it has something running.
- [x] One content animation for every island app: all content sits in one row, a swipe slides it (one leaves, the next
      comes in) and opening lowers it from the top the same way, for pages and native cards alike.
- [x] The closed island shows the title beside the icon, in a mode picked in Settings → Apps → Island: icon only, short
      (default), long, scrolling, or briefly (`IslandTitleMode`); both ears widen to fit it.
- [x] Double-click the island opens the app on show; right-click offers "Island settings…"; Settings has Zones and Island
      pages (display and, without a notch, sideways position; the title mode moved there).
- [ ] The same covered-items menu for app menus (File, Edit…) under the left ear, for apps with long menus.

### 6. More zones and devices
- [ ] DeliveryServer serves the per-device `main` entry (`phone.html` for `ios`) to phones.
- [ ] iPhone: island as a Live Activity in the Orc Player (Delivery 3).
- [ ] Mac `menuBar` zone (status item with a menu or a small page), then `widget`.
- [ ] Windows player.

## Chat, menus and shortcuts

- [x] "@" in the chat input lists style systems and zones (devices), filter as you type, arrows / return to pick; the
      plus menu has "Style system" and "Zone or device" rows that open the same list. `@linear` styles the app,
      `@island` makes the builder add the island zone (`ComposerMention`).
- [x] Options menu (settings, shortcuts): "Style system" submenu (the default system) and, for an app with zones besides
      its main page, a "Zones" block listing zone and devices.
- [x] One popup for Orc's pages (`OrcPopup`): Settings (⌘,; no longer a tab), Shortcuts (⌘/) with a sub-tab for Orc and one
      per app that lists shortcuts (the app in front always), search across all, and Agent instructions. Apps list keys
      with manifest `shortcuts` (`AppShortcuts.swift`).
- [x] Agent instructions live in `AgentInstructions` (builder prompt, island, shortcuts) and Settings shows them with
      the design guide, style system and skills; the Chat agent is told to save an app's shortcuts and keep them current.
- [x] App settings: manifest `settings` (toggle, choice, number, text) shows on the app's page under Settings → App settings;
      Orc keeps the values and the page reads them with `orc.settings.get/all/set/on` (`AppSettingsSpec.swift`).
- [x] App tests: after every change the Chat agent makes, Orc runs built-in checks on every app (scripts parse, JSON
      reads, linked files exist, TypeScript compiles, backend parses, page loads with no errors) plus the app's own manifest
      `tests` (dom: a script in the live page; visual: screenshot plus optional script). Failures go back to the agent with
      screenshots, up to 3 fix rounds per request; the outcome shows under the reply. Tab right-click → Run Tests runs them
      by hand (`AppTestSpec.swift`, `AppTestRunner.swift`, `ChatStore.runTests`).
- [x] App tests, round 2: the user's request outranks old tests (the follow-up quotes it and the agent rewrites outdated
      tests); a fix that leaves the same failures stops the loop; the "updated" notice and the Commit banner wait until the
      tests pass; test follow-ups show as a compact card; Settings → Tests (switch, fix rounds, built-in checks, every app's
      last result) and a page per app (its tests, scripts, screenshots, Run Tests).
- [ ] App tests, next: let the agent run tests on demand (an `orc_tests` tool); a visual check by look (screenshot to the
      agent) when nothing failed.
- [ ] Runtime `orc.shortcuts.set([...])` for shortcuts that change with the app's state.
- [ ] Add `shortcuts` to Light Music, Notes and the other installed apps.
- [ ] Per-chat style system (the "@" choice today only applies to that message).

## Fixes

- [x] Fix the menu bar: items macOS hides behind the notch (no room left) or the island's ears cover are listed in Orc's
  own menu bar menu under "Hidden menu bar items", with their real picture (Screen Recording) and app name (Accessibility);
  choosing one opens it. The island's own covered-items button is gone. Orc's menu bar icon starts near the right so the
  notch does not hide it.

## Review notes

- 2026-11-03, Notes `js/island.js` (written by the Chat agent from the island instructions): correct use of the API,
  updates only on change, ends on `pagehide`. Gaps are items 1 and 3 above.
