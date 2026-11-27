# QA

A headless quality pass for Orc and its mini apps, plus a log that scheduled QA agents write to.

## The pass: `script/qa.sh`

Run it from the repo root. It never launches or kills Orc and exits 1 when a check fails.

| Check | What it does |
|---|---|
| `js-syntax` | `node --check` on every JS file of every app in `~/Library/Application Support/OrcPM/Apps/` and `MiniApps/` (`vendor/` skipped), plus inline `<script>` blocks in the apps' HTML |
| `manifests` | `schemaVersion` 1, `id` `name` `kind` `entry` present, entry, backend entry and surface entries exist, `icon.svg` or `icon.png` exists, permissions are known (read from `RuntimeWebAppPermission`), `mediaManage` only in Library, unique test ids |
| `dom-tests-static` | Manifest dom tests are **not executed** (that needs a real page and there is no jsdom). It checks that each test script parses and warns when a `#id` it uses appears nowhere in the app. Orc runs the real tests after each chat change |
| `swift-tests` | `./script/test.sh` (slow). `QA_SKIP_SWIFT=1` skips it |
| `browser-tests` | `node --test BrowserExtension/tests/*.test.mjs` |
| `docs` | Files named in the docs exist; `mediaManage` is in `docs/media.md` and `AgentInstructions.swift`; warns about permissions missing from `AgentInstructions.swift` |

Output: `~/Library/Application Support/OrcPM/QA/runs/<ISO>.json` (full result), one `qa-run` line in `QA/log.jsonl`, and a
readable summary on stdout. Statuses are `pass`, `fail`, `warn` (does not fail the run) and `skip`.

## The log

`QA/log.jsonl`, one JSON object per line: `time` (ISO), `kind` (`qa-run`, `fix`, `note`), `summary`, `files`, `result`
(`pass`, `fail`, `fixed` or null) and, for runs, `details` (counts and per-check failures). Every write also copies the file to
`OrcPM/Data/qa-log/log.jsonl`, which is the data folder of the **QA Log** mini app (`Apps/qa-log`); a backend cannot read
outside its own data folder, so the app reads that copy. Never edit the log by hand.

Add entries with the helper, never by writing the file:

```
script/qa-log.sh fix "Planner: add the missing icon.svg" "/path/to/changed/file" ...
script/qa-log.sh note "Swift tests skipped: another build was running"
```

## Rules for scheduled QA agents

1. Run `script/qa.sh` (add `QA_SKIP_SWIFT=1` only when another SwiftPM build is running, and log a `note` saying so).
2. Fix only **clear bugs** with a small, local cause: a syntax error, a manifest key that points at a missing file, a stale doc path. Anything that needs a design decision, touches several areas or changes behaviour goes into a `note`, not into code.
3. **Never commit, push, stash, switch branch or reset.** Leave edits in the working tree (and in the app's own folder) for the owner to review.
4. **Never touch user data**: nothing under `OrcPM/Data/`, `Media/`, `Chat/`, `Trash/`, `state.json`, tokens, or the QA log itself except through `qa-log.sh`.
5. Do not launch, kill or rebuild Orc. Compile-check Swift with `./script/build_and_run.sh --bundle` only when you changed Swift.
6. Log **every** change with `script/qa-log.sh fix "<what and why, one line>" <changed files...>`, right after making it.
7. Re-run `script/qa.sh` after fixing, so the log ends with a run that shows the new state. List what you left unfixed in a final `note`.
8. Several agents may work in the repo at once: re-read a file right before editing it and keep the edit small.
