#!/usr/bin/env bash
# Downloads the Monaco editor (the part of VS Code that edits text) from npm into Vendor/monaco, for the file editor.
# Run once; the bundle scripts call it when Vendor/monaco is missing. Needs npm.
set -euo pipefail

VERSION="${ORC_MONACO_VERSION:-0.52.2}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET="$ROOT_DIR/Vendor/monaco"

if [[ -f "$TARGET/vs/loader.js" && -f "$TARGET/.version" && "$(cat "$TARGET/.version")" == "$VERSION" ]]; then
  exit 0
fi

command -v npm >/dev/null || { echo "npm is needed once to download Monaco (brew install node)" >&2; exit 1; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
(cd "$WORK" && npm pack "monaco-editor@$VERSION" --silent >/dev/null && tar xzf monaco-editor-*.tgz package/min/vs package/LICENSE)

rm -rf "$TARGET"
mkdir -p "$TARGET"
cp -R "$WORK/package/min/vs" "$TARGET/vs"
cp "$WORK/package/LICENSE" "$TARGET/LICENSE.txt"
# Only English is used; the other message catalogs are about 3 MB.
rm -f "$TARGET"/vs/nls.messages.*.js
echo "$VERSION" >"$TARGET/.version"
echo "Monaco $VERSION vendored into Vendor/monaco"
