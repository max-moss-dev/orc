# Roadmap: Orc as a personal app factory for every device

Written 2026-10-29. Planning only; nothing here is built yet. Complements `docs/HANDOVER.md` (current state) and `docs/delivery.md` (Delivery 1-2, Mac-hosted).

## Goal

One evening: open the Mac, tell Chat "I need an app for my watch" (or phone, or Android TV). A few minutes later the app is on that device, running by itself, with no Mac needed to use it. Apps feel native, are fast, and are not boxed into a thin web sandbox. Data can be shared between devices through a connector.

## Principles

1. **Mac / Windows / Linux are authoring hosts.** They run Chat (codex / claude), git, builds and publishing. They define which apps exist and where they go.
2. **Other devices are players.** They run apps standalone, update from git releases, and work offline. The Mac is not in the runtime path.
3. **Every app declares the platforms it works on** and the capabilities it needs. A device only shows apps it can run.
4. **The contract is the product**: manifest + `window.orc` bridge + capability list. Hosts and players are replaceable implementations of it.
5. **Update from tagged releases, not `main`**: version, hash, rollback.

## The ground-level decision: how an app renders natively

A webview alone does not meet "native feel", and it cannot run on watchOS or tvOS at all. Three tiers, one contract:

- **Tier A, web app + native bridge** (phone, tablet, Android TV, desktop). Webview with a shared Orc UI kit (native-looking components, gestures, haptics, native navigation through the bridge). Fastest to ship, most flexible, still a webview.
- **Tier B, declarative native UI + JS logic** (watch first, later anywhere). The app ships a screen description (list, text, button, chart, toggle, ...) plus a small JS logic bundle (JavaScriptCore on Apple, QuickJS on Android). Each player renders it with real native views. Small widget vocabulary fits watch and TV well.
- **Tier C, generated native project** (escape hatch). Chat writes SwiftUI / Kotlin, the Mac builds, signs and installs onto your own devices. Full native, slower, needs Xcode / Android SDK / signing. Only for apps that need it.

Decision needed before Phase 3: accept A + B now, C later. No single cross-platform stack covers watch + TV + desktop natively, so a custom small renderer for Tier B is unavoidable.

## Phases

### Phase 0: decisions and spikes (week 1)
- Confirm the three tiers above and the product name (handover item 9). `window.orc`, `orc-miniapp`, `_orc._tcp` become public API; rename before freezing.
- Check current Apple guidelines 2.5.2 and 4.7 text (downloaded mini apps with native API access).
- Spike: Tier B renderer on watchOS (SwiftUI + JavaScriptCore) with 5 widgets. Spike: Android player as Capacitor vs plain Kotlin WebView.
- Enroll in the Apple Developer Program (needed for TestFlight; approval can take days).
- Land or park the uncommitted `ChatEngine` / `ClaudeStreamParser` work (handover task 4) so the chat layer is stable.

### Phase 1: ground-level contract (weeks 1-3)
- Manifest v2: `platforms` (list, e.g. mac, windows, linux, ios, android, tv, watch), `requires` (capabilities), `minPlayerVersion`, `standalone`, `tier`.
- Bridge v1 split into `core` (every platform) and per-platform extras; `getCapabilities` is the truth. Mac-only calls (cpu, active apps, containers, workers, tasks) are marked host-only.
- `orc.storage`: local key-value / documents that work on every device. No reliance on `Data/<slug>` or a backend for app state.
- Chat prompt: ask which platforms, write standalone by default, no `server.js` unless Mac-only, avoid very new CSS/JS (old webviews).
- Tests: manifest parsing, capability gating, storage contract. Conformance test suite for the bridge (reused by every player later).

### Phase 2: library, registry, release flow (weeks 3-5)
- **Library**: a `library.json` (in a git repo you own) listing installed apps, versions and per-device assignment. The primary host edits it; devices read it. This is what "primary platform defines what is installed elsewhere" means.
- **Publish**: Chat finishes an app, Orc tags a release, builds a bundle zip, computes a hash, optionally signs it, and pushes. One "Publish" step, no manual git.
- "Install from GitHub" and merge-from-upstream (handover task 2); manifest v2 enforcement and permission diff on update (task 3).
- **Delivery to devices**: poll the library for changes, plus a push signal (LAN WebSocket when near, a small realtime channel when remote) so "a few minutes" holds. Pairing stays as the dev-preview path.

### Phase 3: Android and Android TV player (weeks 4-8)
- App list from the library, offline cache, update from release, hash check, rollback.
- Bridge core plus first native extras (notifications, haptics, files, clipboard).
- TV: D-pad / focus navigation convention in the UI kit, 10-foot layout, remote key mapping.
- **Milestone M1**: ask Chat for a TV app on the Mac, it appears on the Android TV in minutes, works with the Mac off.
- Android has no JS-in-WebView restriction like iOS, so it proves the model first.

### Phase 4: iOS player and native-feel kit (weeks 7-11)
- iOS player through TestFlight (open flavor, any app). Build flavors: *open* vs *store* (no third-party install, limited bridge) so the App Store path stays possible.
- Orc UI kit: native look, 60 fps guidance, system gestures, safe areas, haptics, share sheet, camera, location, push.
- Performance budget per app (startup time, bundle size) enforced at publish time.
- **Milestone M2**: same app runs on Mac, iPhone, Android with native feel.

### Phase 5: watch (weeks 10-14)
- Tier B renderer on Apple Watch and Wear OS; apps reach the watch through the paired phone (watch install paths differ per OS).
- Complications / tiles, short sessions, glanceable UI.
- Chat learns the Tier B vocabulary and generates watch apps from it.
- **Milestone M3**: the "evening watch app" scenario end to end.

### Phase 6: data connectors (months 3-5)
- `orc.data`: documents and collections behind adapters (local, then one hosted DB such as Supabase / Postgres, later iCloud / Drive / Firebase).
- Schema declared in the manifest, per-app scopes, offline queue, conflict handling (last-write-wins first, CRDT only where needed), end-to-end encryption option, secrets kept in the platform keystore.
- Connector configured once per user, then every app's data is shared automatically across devices.

### Phase 7: Windows and Linux hosts (months 4-6)
- Authoring host on Tauri (webview shell, tray, git, spawn codex/claude, backend supervision with Job Objects / Landlock or bubblewrap). Implements the same contract, so apps and library stay compatible.
- Players for Windows / Linux can come before the full host.

### Phase 8: later (months 6+)
- Tier C native generation for apps that need it.
- App Store flavor and public registry / store, with review and signing.
- tvOS and Apple TV, TLS pinning for the LAN path, internet relay for dev preview.

## Risks

- **Apple distribution rules** (2.5.2, 4.7) limit downloaded apps with native access on the public App Store. TestFlight / team use is safe; public listing needs Apple's input.
- **Tier B renderer is real work**: a widget vocabulary, a layout model and a logic runtime on several platforms. Keep it small and watch-first.
- **Webview engine drift** (WKWebView, Android WebView, WebView2, WebKitGTK): conformance tests plus the chat prompt guard against it.
- **Data sync and encryption** are easy to get wrong; keep adapters few and the schema explicit.
- **Toolchains for Tier C** (Xcode, Android SDK) are heavy and conflict with the current CLT-only setup.
- Single-owner scope: the order above is chosen so each milestone is usable on its own.

## Not changing

Swift core, git per app, manifest and bundle layout, Sparkle for Mac updates, the Delivery server as the optional dev-preview mode.
