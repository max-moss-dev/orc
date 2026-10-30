# Orc: handover for the next AI session

Read this first, then `.ai-canvas/canvases/feature-mugwivqo.json` (the feature board: tasks, decisions, links to earlier chats).
Written 2026-10-27 at the end of a long session. The repo `max-moss-dev/orc` is **private**.

## What Orc is now

A macOS menu-bar / floating-window app. One built-in app, **Chat** (Codex CLI or Claude Code CLI, chosen in Settings → Chat), which creates and edits **mini apps**
(web bundle + optional backend). Every mini app is its own git repository. There is no orchestrator any more
(the name "Orc" comes from that; renaming the product is an open decision, see Open questions).

Removed on purpose: Gemini, the Swift built-in apps (Clipboard History, Active Apps, Music, Image Minifier,
Video Downloader), the Devices panel (to return later inside Settings), demo/starter apps, templates,
declarative runtime apps, Presentations overrides. Do not bring them back; the owner rejected native hard-coded apps.
Missing apps are re-created by the owner as normal git-backed mini apps through Chat.

## Build, test, run

Command Line Tools only (no Xcode). The macOS 27 SDK lacks SwiftUIMacros, so everything uses `MacOSX26.5.sdk`.

- Build + bundle: `./script/build_and_run.sh --bundle` (modes: run, --bundle, --debug, --logs, --verify). Bare `swift build` fails.
- Tests: `./script/test.sh` (Swift Testing, 81 tests; it adds the framework search paths CLT needs). No XCTest on this Mac.
- Deployment target macOS 13 (an Intel Mac runs Ventura). macOS 14-only SwiftUI APIs go through `Views/OSCompat.swift`.
- `swift-tools-version` is 5.9 (Xcode 15.2 on Ventura). Not verified with a real Swift 5.9 toolchain.
- Before relaunching Orc: stop it (`pkill -x Orc`), then `./script/build_and_run.sh run`. Its data is real, see below.

## Code map

- `Stores/AppStore.swift` (~2150 lines): app list, loading apps from `Apps/`, install/delete of chat-created apps, bridge methods. Still too big.
- `Stores/ChatStore.swift`: chat conversations, runs the chosen engine (`AppSettings.chatWorker`, per-engine models, command line, login check and errors in `Services/ChatEngine.swift`; Claude's stream-json parser in `ClaudeStreamParser.swift`) via `Services/ChatReplySession.swift`, handles the `orc-miniapp` and `orc-git` blocks in replies.
- `Stores/PersistenceStore.swift`: `state.json` with `.bak`, unreadable files moved aside, `schemaVersion`.
- `Services/AppVersionControl.swift`: per-app git (commit, push, pull, remote update checks); `SecretScanner.swift` blocks commits/pushes with secrets.
  Empty commit message: `Services/CommitMessageGenerator.swift` (prompt, truncation, sanitizer, plus `CommitMessageEngine`, the one-shot sandboxed engine call via `ChatReplySession(plainPrompt:)`); fallback is `AppVersionControlView.suggestedMessage`. Toggle in Settings (`aiCommitMessages`).
  Discard / undo: `discard`, `undoDiscard` use `git stash push -u -m "Orc discarded changes <ISO>"`; restore finds the newest such stash by message and refuses when a stashed file changed again. Stashes older than 30 days are pruned on refresh.
- `Services/MiniAppBackendService.swift` + `AppSandbox.swift`: backends (node/python3/bun/deno) run under `sandbox-exec`.
- `Services/AppTrash.swift`: Orc's own trash (Settings → Trash), 30 days.
- `Services/Delivery/*`: LAN server that serves mini apps to phones (pairing, WebSocket). Spec in `docs/delivery.md`. No UI at the moment.
- `Services/AppUpdater.swift`: Sparkle wrapper. Inactive when `SUFeedURL`/`SUPublicEDKey` are absent.
- `Services/CLILocator.swift`: finds codex/claude/node/etc. (GUI apps have a minimal PATH). No hard-coded paths.
- `Views/OrcMenu.swift`: Orc's own menu style (dropdowns, right-click menus). Rules for menus, tab bar, buttons and colours: `docs/ui-style.md`.
- `Models/AppModels.swift`: models, manifest (`RuntimeWebAppManifest`, schema 1 plus optional v2 fields `version`, `repo`, `minOrcVersion`, `install`, `feedback`), `WorkerKind` (codex, claude).

## Data layout (`~/Library/Application Support/OrcPM`)

```
Apps/<slug>/   one git repo per app (manifest.json, index.html, server.js, ...), slug from the app name
Data/<slug>/   runtime data (ORC_APP_DATA), never in git
Trash/         AppTrash entries (entry.json + items/)
Chat/          conversations
state.json, state.json.bak, delivery.json, github-token (plain file, mode 600; Keychain after Developer ID signing)
```

Current apps: light-music, youtube-downloader, tasks, app-updates, varta, montazh, heavy-process, storage.
Backups made during the session are in `~/orc-backup-2026-10-27/` (state.json, old MiniApps layout, old clipboard history).

## Security model (implemented)

- Codex tasks default to `workspace-write`; chat replies run `codex exec --sandbox read-only` **inside `sandbox-exec`**
  (reads limited to the app folder, `~/.codex`, runtime install; writes only `~/.codex` and temp). Fail closed if `sandbox-exec` is missing.
  Claude chat replies run `claude -p` (tools Read/Glob/Grep only, `dontAsk`, `--safe-mode`, prompt on stdin) inside `AppSandbox.claudeChatProfile`.
- The AI commit message sends the staged diff (about 12k characters, binary/lockfile bodies omitted) to the selected Chat engine, only after the secret scan passed. Off in Settings.
- Backends: read the app folder (read-only), read/write `Data/<slug>`, network allowed, rest of HOME denied. User approves each backend fingerprint.
- In an app conversation, `orc-git` can only act on that app. `installChatMiniApp` refuses other apps and unsafe paths.
- Not encrypting data at rest (FileVault + user permissions are the boundary). Known gaps: file existence in HOME can leak through `stat`;
  the secret scan looks at the net diff only; LAN server is plain HTTP with a 6-digit pairing code.
- Verified: a real Claude chat reply through the sandbox (2026-10-29). Not verified end to end: a model request through the sandboxed `codex exec` (Codex was signed out on that Mac; it reaches the API and fails with 401), and a real backend start through Orc under the sandbox.

## Release and updates (state at the end of the session)

- Plan and status: task `tdualmac` on the canvas, doc `docs/release.md`.
- Ad-hoc signing only (no Apple Developer ID, none planned). Updates: Sparkle 2 with an Ed25519 key kept as a **file**
  (`~/.config/orc-release/sparkle_ed25519.key`, mode 600, never print or commit it; no Keychain). Public key is in `script/sparkle_public_key.txt`.
  If the key is lost, installed copies cannot update and must be reinstalled.
- Release host: a separate **public** repo `<owner>/orc-releases` (default `max-moss-dev/orc-releases`, override with `ORC_RELEASES_REPO`).
  Feed: `https://github.com/<owner>/orc-releases/releases/latest/download/appcast.xml`.
- `script/release.sh` (dry run by default; `--publish` runs `gh release create`) builds a universal (arm64 + x86_64) DMG, minos 13.0.
- **Blocked**: on 2026-10-27 `--publish` failed with HTTP 404 because `max-moss-dev/orc-releases` does not exist (public page 404, `gh api` 404).
  The owner said they created it; most likely it lives under another GitHub account. `gh` has several accounts logged in
  (`max-moss-dev` active, `valdimir2908`, GHE `vladimir`). Do not use another account's token without the owner naming it.
  Ask once for the exact `<owner>/orc-releases`, then run `ORC_RELEASES_REPO=<owner>/orc-releases ./script/release.sh --publish`
  (the repo needs at least one commit; the tree must be clean) and check the appcast and DMG URLs with `curl -I`.
- Never verified: an actual update 0.1.0 → 0.1.1, running the DMG on macOS 13, Gatekeeper path. First launch on a Mac without
  Developer ID needs `xattr -dr com.apple.quarantine /Applications/Orc.app`.

## Two-Mac setup (decided 2026-10-27, after a swap)

- Intel Mac (macOS 13 Ventura, Sonoma unsupported by the hardware): **core** development and releases. Max toolchain there is Xcode 15.2
  (Swift 5.9.2); Swift Testing needs Swift 6, so tests will not run there. The Sparkle key should be created on that Mac (`./script/release.sh --init-keys`).
  Until it is set up, releases can be cut on the Apple Silicon Mac (a key file was created there, see above).
- Apple Silicon Mac (macOS 26, current machine): **mini app** authoring. Core updates arrive through Sparkle; mini apps travel through GitHub
  (each app is its own repo, `AppVersionControl` already checks remotes and pulls).
- Missing: an "Install from GitHub" flow (clone a repo into `Apps/<slug>`, validate the manifest, approve the backend, handle slug/id collisions).
- Mini apps written on the Ventura Mac run in Safari 16 web views: avoid very new CSS/JS. The chat prompt does not say this yet.

## Open tasks (see the canvas for the authoritative list)

1. Unblock the first release publish (above).
2. "Install from GitHub" in Orc; merge-from-upstream for cloned apps (currently `pull --ff-only`).
3. Registry/store of apps (`orc-registry` index of repos), manifest v2 enforcement (`minOrcVersion`, `install`), permission diff on update.
4. Codex vs Claude Code for chat is done (Settings → Chat picker; before a choice the installed CLI is used). Still open: onboarding, Claude model list is fixed aliases (sonnet/opus/haiku), Claude replies show text per message (no token streaming), existing users keep Codex because the old default was saved.
5. Feedback: "Send feedback" → GitHub issue with diagnostics; per-app `feedback` field.
6. Voice (dictation) out of the chat into its own module/app; it was unstable (see `tasks.md`).
7. Redesign Chat and Settings; split `AppStore.swift` and `FloatingPanelView.swift`.
8. Devices UI moves from an app into Settings (far future); Orc Player for phones (tdeliv3/4).
9. Rename the product (no orchestrator any more). The identifiers `ai.orc.pm`, `OrcPM`, `window.orc`, `orc-miniapp`, `orc-git`,
   `_orc._tcp` become public API for third-party apps, so decide before publishing.
10. Tests for the delivery pairing and rate limit are still missing.
11. Later: more Mac areas for mini apps, such as an edge sidebar and a dynamic-island style bar at the top of the screen, and the ability to build apps for them (canvas task `tmacareas`). Idea only; nothing built.

## Working agreements with the owner (Vlad)

- Answer in Ukrainian, terse. Do not ask again about things already decided in this document or the canvas.
- Follow `CLAUDE.md`: work from the feature canvas, keep task ids stable, put outcomes in task `note`s, link your chat in `data.links`.
- Keep the task count low: add steps to an existing task instead of creating new ones for the same functionality.
- Workers/subagents run on Sonnet. No git worktrees by default. Merge/push only when the owner says so (he has been saying "push to main",
  meaning a fast-forward of `main`; the branch `feature/delivery-stream-proxy` is kept equal to it).
- Use `Co-Authored-By` trailer in commits as configured for the session. Do not commit secrets or the Sparkle private key.
- Things the harness blocked during this session (do not work around, ask the owner): creating public GitHub repos, exporting private keys from
  the Keychain, using another `gh` account's token.
- Before anything destructive in `~/Library/Application Support/OrcPM`, copy it first.
