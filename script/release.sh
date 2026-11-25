#!/usr/bin/env bash
# Builds a signed Orc.app, wraps it in a DMG or ZIP and (when a Sparkle key exists)
# signs it and writes appcast.xml. Default is a dry run: nothing is uploaded.
set -euo pipefail

usage() {
  cat <<USAGE
usage: script/release.sh [--allow-dirty] [--apple-silicon] [--zip] [--publish]
       script/release.sh --init-keys

  (default)      Dry run: build, assemble, create the DMG, sign + write appcast.xml if a key exists.
                 Output goes to dist/release/. Never uploads.
  --allow-dirty  Do not require a clean git tree.
  --apple-silicon  Build for arm64 only instead of a universal binary.
  --zip            Package Orc.app as a ZIP instead of a disk image.
  --publish      After building, run 'gh release create v<VERSION>' in \$ORC_RELEASES_REPO
                 (default max-moss-dev/orc-releases) attaching the archive and appcast.xml.
  --init-keys    One-time, on the Mac that cuts releases: creates an Ed25519 signing key as a plain file
                 (no Keychain) at $KEY_FILE, mode 600, and writes only the PUBLIC key to
                 script/sparkle_public_key.txt. Back the key file up in a password manager and never
                 commit it: losing it means installed copies can no longer be updated.
                 Override the location with ORC_SPARKLE_KEY_FILE.

The version comes from VERSION. The build number is the git commit count unless ORC_BUILD_NUMBER is set.
The appcast lists the latest release only (it is served from releases/latest/download).
USAGE
}

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/script/lib/bundle.sh"
KEY_FILE="${ORC_SPARKLE_KEY_FILE:-$HOME/.config/orc-release/sparkle_ed25519.key}"

ALLOW_DIRTY=0
APPLE_SILICON=0
ZIP=0
PUBLISH=0
INIT_KEYS=0
for arg in "$@"; do
  case "$arg" in
    --allow-dirty) ALLOW_DIRTY=1 ;;
    --apple-silicon) APPLE_SILICON=1 ;;
    --zip) ZIP=1 ;;
    --publish) PUBLISH=1 ;;
    --init-keys) INIT_KEYS=1 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

if [[ $INIT_KEYS -eq 1 ]]; then
  [[ ! -e "$KEY_FILE" ]] || { echo "A key already exists at $KEY_FILE; refusing to overwrite it." >&2; exit 1; }
  resolve_sdk_args
  KEYGEN_DIR="$(mktemp -d)"
  SWIFTC_SDK=()
  [[ ${#SDK_ARGS[@]} -gt 1 ]] && SWIFTC_SDK=(-sdk "${SDK_ARGS[1]}")
  swiftc ${SWIFTC_SDK[@]+"${SWIFTC_SDK[@]}"} -o "$KEYGEN_DIR/keygen" "$ROOT_DIR/script/lib/ed25519_keygen.swift"
  umask 077
  mkdir -p "$(dirname "$KEY_FILE")"
  "$KEYGEN_DIR/keygen" >"$KEYGEN_DIR/out"
  sed -n 1p "$KEYGEN_DIR/out" >"$KEY_FILE"
  sed -n 2p "$KEYGEN_DIR/out" >"$SPARKLE_KEY_FILE"
  rm -rf "$KEYGEN_DIR"
  echo "Private key written to $KEY_FILE (mode 600). Public key written to script/sparkle_public_key.txt. Commit the public key."
  echo "BACK UP $KEY_FILE in a password manager now and never commit it."
  exit 0
fi

VERSION="$(app_version)"
BUILD="$(build_number)"
OUT_DIR="$ROOT_DIR/dist/release"
APP="$OUT_DIR/$APP_NAME.app"
ARCHIVE="$OUT_DIR/$APP_NAME-$VERSION.dmg"
if [[ $ZIP -eq 1 ]]; then ARCHIVE="$OUT_DIR/$APP_NAME-$VERSION.zip"; fi
APPCAST="$OUT_DIR/appcast.xml"

if [[ $ALLOW_DIRTY -eq 0 && -n "$(git -C "$ROOT_DIR" status --porcelain)" ]]; then
  echo "Git tree is not clean. Commit first or pass --allow-dirty." >&2
  exit 1
fi

echo "==> Orc $VERSION (build $BUILD), repo $RELEASES_REPO"
cd "$ROOT_DIR"
resolve_sdk_args
if [[ $APPLE_SILICON -eq 1 ]]; then
  BUILD_ARGS=(-c release --build-system native --arch arm64)
  VERIFY_ARCH=arm64
else
  BUILD_ARGS=(-c release --arch arm64 --arch x86_64)
  VERIFY_ARCH=x86_64
fi
BUILD_ARGS+=(${SDK_ARGS[@]+"${SDK_ARGS[@]}"})
swift build "${BUILD_ARGS[@]}"
BINARY="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)/$APP_NAME"

mkdir -p "$OUT_DIR"
rm -f "$APPCAST"
assemble_bundle "$APP" "$BINARY"

echo "==> Verifying bundle"
ARCHS="$(lipo -archs "$APP/Contents/MacOS/$APP_NAME")"
echo "archs: $ARCHS"
if [[ $APPLE_SILICON -eq 1 ]]; then
  [[ "$ARCHS" == arm64 ]] || { echo "Binary is not arm64." >&2; exit 1; }
else
  [[ "$ARCHS" == *arm64* && "$ARCHS" == *x86_64* ]] || { echo "Binary is not universal." >&2; exit 1; }
fi
MINOS="$(vtool -arch "$VERIFY_ARCH" -show-build "$APP/Contents/MacOS/$APP_NAME" | awk '/minos/ {print $2; exit}')"
echo "minos ($VERIFY_ARCH): $MINOS"
[[ "$MINOS" == "$MIN_SYSTEM_VERSION" ]] || { echo "Expected minos $MIN_SYSTEM_VERSION." >&2; exit 1; }
codesign --verify --deep --strict "$APP"
echo "codesign: ok (${SIGN_IDENTITY:-ad-hoc})"

if [[ $ZIP -eq 1 ]]; then
  echo "==> Creating ZIP"
  rm -f "$ARCHIVE"
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$ARCHIVE"
  unzip -tq "$ARCHIVE"
else
  echo "==> Creating DMG"
  STAGE="$(mktemp -d)"
  trap 'rm -rf "$STAGE"' EXIT
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -ov -format UDZO "$ARCHIVE" >/dev/null
  hdiutil verify "$ARCHIVE" >/dev/null
fi

if [[ -z "$(sparkle_public_key)" || ! -x "$SPARKLE_BIN/sign_update" || ! -f "$KEY_FILE" ]]; then
  cat <<MSG

No Sparkle signing key available, so the archive is NOT signed and no appcast.xml was written.
Create the key once with:
  script/release.sh --init-keys
It writes the private key to $KEY_FILE (no Keychain) and the public key to
script/sparkle_public_key.txt (commit it, then rebuild). Back up the key file.
MSG
  [[ $PUBLISH -eq 1 ]] && { echo "Refusing to --publish without a signed appcast." >&2; exit 1; }
  echo; ls -l "$OUT_DIR"
  exit 0
fi

echo "==> Signing the archive and writing appcast.xml"
SIGNATURE_ATTRS="$("$SPARKLE_BIN/sign_update" --ed-key-file "$KEY_FILE" "$ARCHIVE")"   # sparkle:edSignature="..." length="..."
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
$(if [[ $APPLE_SILICON -eq 1 ]]; then printf '      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>\n'; fi)
      <enclosure url="https://github.com/$RELEASES_REPO/releases/download/v$VERSION/${ARCHIVE##*/}"
                 type="application/octet-stream"
                 $SIGNATURE_ATTRS />
    </item>
  </channel>
</rss>
XML
echo "appcast: $APPCAST"

if [[ $PUBLISH -eq 1 ]]; then
  echo "==> Publishing v$VERSION to $RELEASES_REPO"
  gh release create "v$VERSION" "$ARCHIVE" "$APPCAST" --repo "$RELEASES_REPO" --title "Orc $VERSION" --notes "Orc $VERSION"
else
  echo "Dry run: nothing uploaded. Re-run with --publish to create the GitHub release."
fi
echo; ls -l "$OUT_DIR"
