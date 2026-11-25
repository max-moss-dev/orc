#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BRIDGE_DIR="$HOME/Library/Application Support/OrcPM/bin"
MANIFEST_DIR="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
BRIDGE_PATH="$BRIDGE_DIR/orc-browser-host"
MANIFEST_PATH="$MANIFEST_DIR/ai.orc.browser_activity.json"

mkdir -p "$BRIDGE_DIR" "$MANIFEST_DIR"
install -m 755 "$ROOT_DIR/BrowserExtension/orc-browser-host" "$BRIDGE_PATH"
BRIDGE_PATH="$BRIDGE_PATH" /usr/bin/perl -MJSON::PP -e '
  print JSON::PP->new->pretty->encode({
    name => "ai.orc.browser_activity",
    description => "Orc Browser Activity",
    path => $ENV{"BRIDGE_PATH"},
    type => "stdio",
    allowed_origins => ["chrome-extension://bbiohdjmnjihfcbkbfnafgkpdilgmeod/"],
  });
' > "$MANIFEST_PATH"
printf 'Chrome extension folder: %s\n' "$ROOT_DIR/BrowserExtension/chrome"
