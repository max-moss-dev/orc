# Devices and surfaces

An Orc app is one web bundle that can show up in several places. Two axes decide where:

- **Devices** (`targets` in `manifest.json`): where the app runs at all. `mac` is always there; `web`, `ios`,
  `android`, `tv` go through the delivery protocol (docs/delivery.md); `windows` is in the model, with no player yet.
- **Surfaces** (`surfaces` in `manifest.json`): zones inside a device. `main` is the app's own screen and exists
  on every device. Other zones exist only when the app declares them.

```json
{
  "targets": ["mac", "ios"],
  "surfaces": [
    { "zone": "island", "entry": "island.html", "devices": ["mac"] },
    { "zone": "main", "entry": "phone.html", "devices": ["ios"] }
  ]
}
```

- `zone`: the zone name. Unknown names are kept, so a manifest written for a newer Orc round-trips.
- `entry`: a page of its own for that zone. Without it, `main` uses the manifest's `entry` and other zones show
  native content the app sends (see below). A per-device `main` entry is how an app ships a "phone version".
- `devices`: which devices the surface is for; omitted means every device in `targets`.

Declaring a zone is the permission to use it. Code: `Sources/Orc/Models/AppSurfaces.swift`.

## Support matrix

| Zone | mac | ios | android | web | tv | windows |
|---|---|---|---|---|---|---|
| `main` | yes | yes | yes | yes | yes | planned |
| `island` | yes (notch) | planned (Dynamic Island / Live Activity) | planned (live notification) | — | — | — |

`SurfaceZone.support(on:)` is the source of truth. Next zones to add the same way: `menuBar` (Mac menu bar item),
`widget` (desktop / home screen widget), `lockScreen`, `sidebar` (Mac edge panel), `watch`.

## Planned places (2026-11-07)

Where an app can end up, by kind. Planned only; nothing below exists except `mac`, `island` and the `web`/`ios`/`android`
delivery described in docs/delivery.md.

- **Hosts that show the HTML bundle**: Mac app, web app, iOS, Android, Windows and Linux (a Runtime, not a port of the
  SwiftUI core), browser extension (Chrome and Firefox share one WebExtension).
- **Native cards that show data only** (`IslandContent`): Mac island, iOS Live Activity, Watch.
- **Chat channels** (no HTML; they call the app's `tools`): Telegram, WhatsApp, Instagram, Viber. A bot is one more client of
  the tools the chat already uses.

| Place | Effort | Notes |
|---|---|---|
| Web app | low | static bundle on GitHub Pages or Cloudflare Pages, or a token-protected tunnel to the Mac |
| Telegram bot | low | token from @BotFather; long polling needs no public URL, so it only works while the Mac is on |
| Android | medium | APK needs no store; Play allows JavaScript in a WebView |
| Chrome / Firefox | medium | thin extension with a side panel over the web app; Chrome MV3 forbids remote code |
| iOS | high | $99 account and App Review; guideline 4.7.2 blocks a native bridge for mini apps |
| Windows / Linux | high | Runtime (Tauri or Electron) that shows bundles; sandbox and agent CLIs differ |
| WhatsApp / Instagram / Viber | very high | webhook only (public HTTPS), business verification, per-platform review or fees |

Suggested order: web, Telegram, browser extension, Android, then the rest. Accounts the user already has (GitHub, Supabase,
Google, Telegram) are preferred over anything we host: see the board task `tplaces`.

## Mac island

A borderless panel over the notch (or a pill at the top centre of a screen without one), above the menu bar,
on every Space and over full-screen apps. Settings → Apps turns it off.

- **Idle**: the physical notch stays black. On a display without a notch, a small handle marks the entry point when
  a mini-app supports the island. Opening by hover starts on Activity, according to the selected open mode.
- **Compact**: an app called `update()`. The shape widens into two ears, with icon or artwork on the left and the
  live value, progress ring or equalizer on the right. Click the compact activity or its announcement to open its
  controls. Items needing a response open Activity.
- **Navigation**: the left ear shows the current page and its Back button. The right ear holds Apps or Open in Orc,
  Pin and Settings. Activity puts items needing attention first and gives the first activity more room.
  Apps shows enabled mini-apps in a grid with running and pinned indicators. Swipe sideways between Activity and
  Apps. Inside a mini-app, the back arrow or rightward swipe returns to where it was opened.
- **Keep in the island** (right-click menu): the app hears `await orc.island.tracked()` and
  `orc.island.on('track', ({ tracked }) => …)` and keeps its status up (Memory & CPU does); Remove from the island the
  same way (`islandTrackedApps`).
- **Right-click** (a launcher tile, an app's island page or card, the notch row): one
  menu for that app with icons (`IslandAppMenu`): its name, Open in Orc, Reload (web pages), Show in the notch, Keep in /
  Remove from the island, Close (hides its process until it starts again; Dismiss for something waiting). A page that
  handles `contextmenu` with `preventDefault` shows its own menu instead.
- **Click outside** closes the panel unless it is pinned. Esc closes it and releases the pin while the panel
  has keyboard focus.
- **Closing**: the island (and the hover preview) stays a moment after the pointer leaves it and its margin, 0.4 s by
  default (Settings in the island → Closes: At once / 0.4 / 0.8 / 1.5 s, `islandCloseDelay`).
- **Closed layout**: one activity: its mark (cover or icon) left of the camera, its value (equalizer, ring, live time,
  `trailing`) right of it. No title (the title setting is ignored for now). Each ear is only as wide as its content, so
  the two sides may differ and the island's centre moves off the notch's (`compactEars`, `centerShift`, `islandRect`).
- **Closing**: waiting rows have a Dismiss button. Right-click a running row to hide its activity.
  Something waiting goes away; something running stays hidden however often the app updates it, until the app ends it
  or sends it as `level: 'attention'`. The app gets the action `dismiss` either way. Apps should send a warning under
  its own `id` (for example `'warning'`), so a closed status stays closed after the warning passes.
- **Processes, not apps**: the island shows running processes. A process **starts** when it comes into view (new, starts
  waiting, or `playing` turns true again): it is announced for 3 s in a slightly larger island (Settings in the island →
  Announce: Off / 2 / 3 / 5 s; per app under Announces), then settles. It takes the closed island only when that is
  free; otherwise it joins the list on the overview. A paused process (`playing: false`) leaves the island until it runs
  again (Paused: Leaves / Stays). The app opened last takes the closed island while it runs something: its tab chosen in Orc,
  its page opened in the island, or a row or button of it used in the island (`focus`; Notch: Last opened / Keeps first). When the closed island's process stops or is closed, the newest other one takes over.
  Something waiting for the user still comes first.
- **Shape**: the top corners curve outwards into the menu bar like the notch's own shoulders. A `media` equalizer
  takes its colour from the cover art (average colour, lifted for black), else `tint`.
- **Peeks**: Settings in the island → Peeks: per app, whether something that starts waiting opens the island for a
  moment (`islandQuietApps` lists the quiet ones). Quiet apps' items still go to Waiting.
- **Preview** (default open mode "Preview, click", ends the moment the pointer leaves): resting on the closed island keeps its row (both ears as wide as
  the wider one) and adds one line below: the process's symbol and "title · subtitle", sliding when long (phase
  `preview`, `IslandPreviewLine`). A click opens the island fully. Open or previewing, the pointer may stray
  18 pt to the sides and 28 pt below before it closes (`keepOpenMargin`). Other modes: Hover, Hover after a pause, Click.
- **Mini-app panels** show the app's island page when it provides one, or a native card with its status, progress
  and up to three actions. Vertical scrolling is available to the page. Switching destinations sends the relevant
  island web page its `close` or `open` event. The settings overlay keeps the web view mounted.

Island pages are loaded while the island is on (like widgets), so they can keep the compact island up to date
without the app's tab being open. They are ~380 px wide on black; height via `resize`, 60–480 px, default 150.

## Media in the island

- **Library shelf**: the Library app (`MiniApps/media-library`) declares the island zone without a page; Orc draws a native
  shelf for it (`IslandMediaShelf.swift`): the newest 60 items as thumbnails (Quick Look), filters All / Photos / Video /
  Audio, vertical scroll. A tile drags out as the real file (an `NSDraggingSource`): a readable copy named after the item
  (`$TMPDIR/OrcMediaDrag/<id>/<name>`, an APFS clone) under a rendered card with the thumbnail and the name; a link drags
  as its URL. Once the drag leaves the island, the island closes (unless pinned) so the place to drop is free. A click
  opens the Library in Orc. Right-click a tile to delete it from Library and its groups.
- **Landing pad** (`IslandHelipad.swift`): dragging a media file, PDF, or web link towards the island slides a pad out of
  the notch. The full pad accepts drops and shows "Parked in Library" with a chime and expanding rings after saving. Orc imports local
  files, saves media bytes supplied by the drag as files, and stores HTTP(S) addresses as links. This works through the
  macOS drag pasteboard without a browser extension. To save a browser tab that keeps tab-strip drags internal, drag
  the site's icon or the address from the address bar. A video drag that provides a web address saves the link.
  The Chrome extension offers site-specific previews, collections, and full-size Pinterest image capture.

## System changes and Orc's notifications

- **System HUD** (`SystemHUD.swift`): volume and mute (Core Audio, the virtual main volume macOS itself shows),
  built-in display brightness (private DisplayServices, polled every 0.3 s), keyboard input source, plugged in / on
  battery. Shown in the notch row itself for ~1.6 s, like the macOS overlay moved into the notch: symbol and name left
  of the camera, a slim bar (or the value) right of it. The macOS overlays still show. Settings in the island → System
  turns each off (`islandHUDOff`).
- **Notifications**: while the island is on, Orc's notifications (chat reply finished, app notices, new app versions)
  wait in the island (announced, with Open) instead of macOS banners; Notices → "Island + macOS" sends both
  (`islandNotificationsAlsoMacOS`). The newest few are kept.

## Outside programs (no mini app)

Scripts and agents can show processes too, through `~/Library/Application Support/OrcPM/island.sock` (mode 0600, only
this user) or the `bin/orc-island` command Orc writes next to it on every start (`IslandIngress.swift`):

```sh
orc-island send '{"op":"update","source":"my-build","name":"Build","id":"web","title":"Building web","progress":0.4}'
orc-island send '{"op":"end","source":"my-build","id":"web"}'
orc-island send '{"op":"ask","source":"my-build","id":"deploy","title":"Deploy?","actions":[{"id":"yes","title":"Deploy"}],"timeout":60}'
orc-island hook claude-code < hook-input.json     # what Claude Code's hooks run
```

Fields are those of `orc.island.update`. `ask` waits and answers `{"ok":true,"action":"yes"}` (null on timeout or close).
The first message from a new `source` asks the user (Allow / Don't allow, as a waiting process); the answer is kept in
`islandSources` and can be changed in Settings in the island → Outside. The command stays silent and succeeds when Orc
is not running, so hooks never fail because of it.

**Claude Code** (`ClaudeCodeHooks.swift`; Outside → Connect Claude Code adds the hooks to `~/.claude/settings.json`,
backup in `settings.json.orc-backup`): a prompt starts a live process (project, prompt, then the tool that runs, time
counting up) without a banner or arrival cue. Permission requests can show Allow / Deny in the island for 45 s, and
structured questions can show answer buttons. An ordinary reply appears quietly in the open island. Actionable input
notifications show "needs you". When the session continues, Orc removes its expired notices.

## JavaScript API

```js
orc.environment.device      // 'mac'
orc.environment.surface     // 'main' | 'island'

await orc.surfaces.list()   // { device, surfaces: [{ zone, entry, support }] }
orc.surfaces.post(data, zone?)   // message the app's other pages (one zone, or all but this one)
orc.surfaces.on(event => {})     // { type: 'message' | 'action' | 'open' | 'close', data: { zone, ... } }

const island = orc.island        // same as orc.surface('island')
await island.update({ title, subtitle, icon, trailing, progress, tint, actions: [{ id, title, icon, open? }],
                     style, image, playing, endsAt, startedAt })
// style: 'status' (default) or 'media': artwork (image) left of the camera, an equalizer right of it, no ring;
//   playing: false pauses it: the equalizer stops, and the island leaves it out unless paused ones are kept. image: an https URL or a data:image URL (png/jpeg/gif/webp, ≤300 KB).
// duration (seconds): with progress, the music card shows time played and time left.
// endsAt / startedAt (ms since 1970): Orc draws the time itself each second, counting down or up, in place of trailing.
// id: several activities per app ("main" when left out). level: 'live' (default), 'ambient', or 'attention':
//   it goes to the Waiting page, takes the closed island and opens the island for about 4 s when it arrives.
await island.end('done')         // one activity; end() with no id ends all of the app's
island.on('action', ({ id, activity }) => {})   // activity: which one the button was on; id 'dismiss' = closed in Waiting
// open: true brings Orc forward on the app's tab first, then sends the action (for "Open to-do" and the like)
await orc.app.open()             // the same from any page
await island.end()
await island.resize(120)         // island page height
await island.fly(element, status?) // or a {x, y, width, height} rect in page pixels: that part of the page flies into the notch
                                 //   status (same fields as update) is what it lands as, unless a newer update arrives first.
                                 //   The card morphs into the announcement or compact activity when that view is available.
                                 //   With the panel open it docks at the notch and leaves the current page visible.
                                 //   Call before the associated update so it arrives during the landing.
                                 //   Returns false if no flight is drawn (including Reduce Motion). The status still updates.
island.on('action', ({ id }) => {})
island.on('open', () => {}); island.on('close', () => {})
island.on('message', ({ data }) => {})   // posted by the island page
```

Bridge methods: `getSurfaces`, `surfaceUpdate`, `surfaceEnd`, `surfaceResize`, `surfacePost`
(`Sources/Orc/Services/RuntimeBridgeDispatcher.swift`). `surfaceFly` is handled in `RuntimeWebAppHostView`'s coordinator, since it needs the page's
web view (`Sources/Orc/Services/IslandFlight.swift`). They are not relayed from remote devices: a phone
gets its own native island when the iOS player lands.

## Adding a zone or a device

1. Add the case to `SurfaceZone` or `DeliveryTarget` and fill `support(on:)`.
2. Build the host for it (a controller like `IslandController`, or the device player).
3. Route `surfaceUpdate` etc. for that zone in `RuntimeBridgeDispatcher.surfaceCall`.
4. Mention it in the Chat builder prompt (`ChatReplySession`) and in this file.
