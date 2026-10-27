#!/usr/bin/env bash
# Builds a universal, ad-hoc signed Orc.app, wraps it in a DMG and (when a Sparkle key exists)
# signs it and writes appcast.xml. Default is a dry run: nothing is uploaded.
set -euo pipefail

usage() {
  cat <<USAGE
usage: script/release.sh [--allow-dirty] [--publish]
       script/release.sh --init-keys

  (default)      Dry run: build, assemble, create the DMG, sign + write appcast.xml if a key exists.
                 Output goes to dist/release/. Never uploads.
  --allow-dirty  Do not require a clean git tree.
  --publish      After building, run 'gh release create v<VERSION>' in \$ORC_RELEASES_REPO
                 (default max-moss-dev/orc-releases) attaching the DMG and appcast.xml.
  --init-keys    One-time: run Sparkle's generate_keys, write only the PUBLIC key to
                 script/sparkle_public_key.txt. The private key stays in your login Keychain.
                 Back it up (Keychain Access, or 'generate_keys -x <file>') and keep it secret:
                 losing it means installed copies can no longer be updated.

The version comes from the VERSION file; the build number is the git commit count.
The appcast lists the latest release only (it is served from releases/latest/download).
USAGE
}

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/script/lib/bundle.sh"

ALLOW_DIRTY=0
PUBLISH=0
INIT_KEYS=0
for arg in "$@"; do
  case "$arg" in
    --allow-dirty) ALLOW_DIRTY=1 ;;
    --publish) PUBLISH=1 ;;
    --init-keys) INIT_KEYS=1 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

if [[ $INIT_KEYS -eq 1 ]]; then
  [[ -x "$SPARKLE_BIN/generate_keys" ]] || { echo "Run 'swift package resolve' first (Sparkle tools missing)." >&2; exit 1; }
  "$SPARKLE_BIN/generate_keys"
  pub="$("$SPARKLE_BIN/generate_keys" -p)"
  printf '%s\n' "$pub" >"$SPARKLE_KEY_FILE"
  echo "Public key written to script/sparkle_public_key.txt. Commit it."
  echo "BACK UP THE PRIVATE KEY now: Keychain Access > 'Sparkle' / ed25519 item, or '$SPARKLE_BIN/generate_keys -x orc-sparkle-private.key'."
  echo "Store it somewhere safe and never commit it."
  exit 0
fi

VERSION="$(app_version)"
BUILD="$(build_number)"
OUT_DIR="$ROOT_DIR/dist/release"
APP="$OUT_DIR/$APP_NAME.app"
DMG="$OUT_DIR/$APP_NAME-$VERSION.dmg"
APPCAST="$OUT_DIR/appcast.xml"

if [[ $ALLOW_DIRTY -eq 0 && -n "$(git -C "$ROOT_DIR" status --porcelain)" ]]; then
  echo "Git tree is not clean. Commit first or pass --allow-dirty." >&2
  exit 1
fi

echo "==> Orc $VERSION (build $BUILD), repo $RELEASES_REPO"
cd "$ROOT_DIR"
resolve_sdk_args
BUILD_ARGS=(-c release --arch arm64 --arch x86_64 ${SDK_ARGS[@]+"${SDK_ARGS[@]}"})
swift build "${BUILD_ARGS[@]}"
BINARY="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)/$APP_NAME"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"
assemble_bundle "$APP" "$BINARY"

echo "==> Verifying bundle"
ARCHS="$(lipo -archs "$APP/Contents/MacOS/$APP_NAME")"
echo "archs: $ARCHS"
[[ "$ARCHS" == *arm64* && "$ARCHS" == *x86_64* ]] || { echo "Binary is not universal." >&2; exit 1; }
MINOS="$(vtool -arch x86_64 -show-build "$APP/Contents/MacOS/$APP_NAME" | awk '/minos/ {print $2; exit}')"
echo "minos (x86_64): $MINOS"
[[ "$MINOS" == "$MIN_SYSTEM_VERSION" ]] || { echo "Expected minos $MIN_SYSTEM_VERSION." >&2; exit 1; }
codesign --verify --deep --strict "$APP"
echo "codesign: ok (ad-hoc)"

echo "==> Creating DMG"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null && echo "dmg: verified"

if [[ -z "$(sparkle_public_key)" || ! -x "$SPARKLE_BIN/sign_update" ]] \
   || ! "$SPARKLE_BIN/generate_keys" -p >/dev/null 2>&1; then
  cat <<MSG

No Sparkle signing key available, so the DMG is NOT signed and no appcast.xml was written.
Create the key once with:
  script/release.sh --init-keys
It stores the private key in your login Keychain and writes the public key to
script/sparkle_public_key.txt (commit it, then rebuild). Back up the private key.
MSG
  [[ $PUBLISH -eq 1 ]] && { echo "Refusing to --publish without a signed appcast." >&2; exit 1; }
  echo; ls -l "$OUT_DIR"
  exit 0
fi

echo "==> Signing DMG and writing appcast.xml"
SIGNATURE_ATTRS="$("$SPARKLE_BIN/sign_update" "$DMG")"   # sparkle:edSignature="..." length="..."
PUB_DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
cat >"$APPCAST" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>$APP_NAME</title>
    <item>
      <title>Version $VERSION</title>
      <pubDate>$PUB_DATE</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MIN_SYSTEM_VERSION</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/$RELEASES_REPO/releases/download/v$VERSION/$APP_NAME-$VERSION.dmg"
                 type="application/octet-stream"
                 $SIGNATURE_ATTRS />
    </item>
  </channel>
</rss>
XML
echo "appcast: $APPCAST"

if [[ $PUBLISH -eq 1 ]]; then
  echo "==> Publishing v$VERSION to $RELEASES_REPO"
  gh release create "v$VERSION" "$DMG" "$APPCAST" --repo "$RELEASES_REPO" --title "Orc $VERSION" --notes "Orc $VERSION"
else
  echo "Dry run: nothing uploaded. Re-run with --publish to create the GitHub release."
fi
echo; ls -l "$OUT_DIR"
