# Releasing Orc

Orc is ad-hoc signed (no Apple Developer ID) and updates itself through Sparkle 2 with EdDSA-signed
updates hosted on GitHub Releases of a public repo (default `max-moss-dev/orc-releases`, override with
`ORC_RELEASES_REPO`). Feed: `https://github.com/<repo>/releases/latest/download/appcast.xml`.
The appcast holds the latest release only.

## One-time setup

1. `script/release.sh --init-keys` (run on the Mac that cuts releases) creates an Ed25519 key as a plain
   file, `~/.config/orc-release/sparkle_ed25519.key` (mode 600, override with `ORC_SPARKLE_KEY_FILE`); no
   Keychain is used. Only the public key is written to `script/sparkle_public_key.txt`. Commit that file.
2. Back up the key file into a password manager. Never commit it. If it is lost, installed copies can no longer be updated
   and must be reinstalled by hand.
3. Create the public releases repo (`gh repo create max-moss-dev/orc-releases --public`).

Until the key exists, Sparkle is inactive: Info.plist has no `SUFeedURL`/`SUPublicEDKey`, and Settings says
"Updates are not configured in this build".

## Cutting a release

1. Bump `VERSION` (for example `0.0.2`) and commit. The build number defaults to the git commit count.
   If necessary, use `ORC_BUILD_NUMBER` to set a number higher than the last release's
   `sparkle:version`. Sparkle compares build numbers when it checks for updates.
2. `script/release.sh` is a dry run: universal build (arm64 + x86_64, minimum macOS 13.0), ad-hoc signed
   bundle in `dist/release/Orc.app`, `dist/release/Orc-<VERSION>.dmg`, and, with the key present,
   `dist/release/appcast.xml`. Nothing is uploaded. Use `--apple-silicon` to build for arm64 only.
   The appcast for an arm64-only release declares that hardware requirement. Use `--zip` to package the
   app as a ZIP archive. The generated appcast points to the chosen archive.
3. `script/release.sh --publish` additionally runs `gh release create v<VERSION>` in the releases repo
   with the archive and `appcast.xml`.

## First install on a Mac without Developer ID

1. Download the DMG from the releases page, open it, drag Orc to Applications.
2. Clear the quarantine flag: `xattr -dr com.apple.quarantine /Applications/Orc.app`, or open Orc once and
   use System Settings > Privacy & Security > Open Anyway.

## Updates afterwards

Orc checks once a day (Settings > Updates has a toggle and a "Check for Updates…" button; the app menu
has the same item). Sparkle downloads the DMG, verifies the EdDSA signature against the key in the app,
replaces the app and relaunches. Updates downloaded by Sparkle are not quarantined, so no further
Gatekeeper steps are needed.

## Requirements

- macOS 13 (Ventura) or newer, Intel or Apple Silicon.

## Mac B checklist

- Codex CLI installed and logged in (`codex login`).
- `git` available (Xcode Command Line Tools).
- `node` and `python3` on the PATH (mini apps and their backends).
- Connect GitHub in Settings > GitHub (GitHub CLI or token).
