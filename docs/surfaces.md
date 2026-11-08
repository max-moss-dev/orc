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

- **Idle**: nothing drawn; hovering the notch opens the island when at least one app declares it.
- **Compact**: an app called `update()`. The shape widens into two ears: icon left of the camera, trailing text or a
  progress ring right of it. It shows the app last viewed in the open island while that app has something
  running, else the newest activity.
- **Open**: on hover. Shows the app's island page if it has one, else a native card (title, subtitle, progress,
  up to 3 action buttons). Several island apps get a switcher in the top-left ear and page dots in the top-right
  one; a sideways two-finger swipe over the open island (or a sideways mouse wheel) moves to the next or previous
  app, one per gesture, stopping at the first and the last app. Mostly vertical scrolls stay with the island page. The pages get `close` and
  `open` events as they swipe out and in. Clicking the native card opens the app in Orc.

Island pages are loaded while the island is on (like widgets), so they can keep the compact island up to date
without the app's tab being open. They are ~480 px wide on black; height via `resize`, 60–360 px, default 150.

## JavaScript API

```js
orc.environment.device      // 'mac'
orc.environment.surface     // 'main' | 'island'

await orc.surfaces.list()   // { device, surfaces: [{ zone, entry, support }] }
orc.surfaces.post(data, zone?)   // message the app's other pages (one zone, or all but this one)
orc.surfaces.on(event => {})     // { type: 'message' | 'action' | 'open' | 'close', data: { zone, ... } }

const island = orc.island        // same as orc.surface('island')
await island.update({ title, subtitle, icon, trailing, progress, tint, actions: [{ id, title, icon, open? }] })
// open: true brings Orc forward on the app's tab first, then sends the action (for "Open to-do" and the like)
await orc.app.open()             // the same from any page
await island.end()
await island.resize(120)         // island page height
island.on('action', ({ id }) => {})
island.on('open', () => {}); island.on('close', () => {})
island.on('message', ({ data }) => {})   // posted by the island page
```

Bridge methods: `getSurfaces`, `surfaceUpdate`, `surfaceEnd`, `surfaceResize`, `surfacePost`
(`Sources/Orc/Services/RuntimeBridgeDispatcher.swift`). They are not relayed from remote devices: a phone
gets its own native island when the iOS player lands.

## Adding a zone or a device

1. Add the case to `SurfaceZone` or `DeliveryTarget` and fill `support(on:)`.
2. Build the host for it (a controller like `IslandController`, or the device player).
3. Route `surfaceUpdate` etc. for that zone in `RuntimeBridgeDispatcher.surfaceCall`.
4. Mention it in the Chat builder prompt (`ChatReplySession`) and in this file.
