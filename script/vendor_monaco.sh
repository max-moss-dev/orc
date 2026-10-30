#!/usr/bin/env bash
# Downloads the Monaco editor (the part of VS Code that edits text) from npm into Vendor/monaco, for the file editor.
# Run once; the bundle scripts call it when Vendor/monaco is missing. Needs npm.
set -euo pipefail

VERSION="${ORC_MONACO_VERSION:-0.52.2}"
PRETTIER="${ORC_PRETTIER_VERSION:-3.3.3}"
STAMP="$VERSION+prettier$PRETTIER"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET="$ROOT_DIR/Vendor/monaco"

if [[ -f "$TARGET/vs/loader.js" && -f "$TARGET/.version" && "$(cat "$TARGET/.version")" == "$STAMP" ]]; then
  exit 0
fi

command -v npm >/dev/null || { echo "npm is needed once to download Monaco (brew install node)" >&2; exit 1; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
(cd "$WORK" && npm pack "monaco-editor@$VERSION" --silent >/dev/null && tar xzf monaco-editor-*.tgz package/min/vs package/LICENSE \
  && mkdir pretty && cd pretty && npm pack "prettier@$PRETTIER" --silent >/dev/null && tar xzf prettier-*.tgz package/standalone.js package/plugins package/LICENSE)

rm -rf "$TARGET"
mkdir -p "$TARGET"
cp -R "$WORK/package/min/vs" "$TARGET/vs"
cp "$WORK/package/LICENSE" "$TARGET/LICENSE.txt"
# Only English is used; the other message catalogs are about 3 MB.
rm -f "$TARGET"/vs/nls.messages.*.js
# Prettier turns minified code into readable code for the editor's "Beautify" view.
mkdir -p "$TARGET/prettier/plugins"
cp "$WORK/pretty/package/standalone.js" "$TARGET/prettier/standalone.js"
for plugin in babel estree html postcss typescript markdown; do cp "$WORK/pretty/package/plugins/$plugin.js" "$TARGET/prettier/plugins/$plugin.js"; done
cp "$WORK/pretty/package/LICENSE" "$TARGET/LICENSE.prettier.txt"
echo "$STAMP" >"$TARGET/.version"
echo "Monaco $VERSION and Prettier $PRETTIER vendored into Vendor/monaco"
