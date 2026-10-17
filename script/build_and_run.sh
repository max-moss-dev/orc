#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
APP_NAME="Orc"
BUNDLE_ID="ai.orc.pm"
MIN_SYSTEM_VERSION="14.0"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_MACOS="$APP_CONTENTS/MacOS"
APP_RESOURCES="$APP_CONTENTS/Resources"
APP_BINARY="$APP_MACOS/$APP_NAME"
INFO_PLIST="$APP_CONTENTS/Info.plist"

build_bundle() {
  local build_args=(--build-system native)
  # The current Command Line Tools macOS 27 SDK lacks SwiftUIMacros.
  # Prefer the compatible SDK when available; allow an explicit override.
  local sdk_path="${ORC_SWIFT_SDK:-}"
  local compatible_sdk="$(xcode-select -p)/SDKs/MacOSX26.5.sdk"
  if [[ -z "$sdk_path" && -d "$compatible_sdk" ]]; then
    sdk_path="$compatible_sdk"
  fi
  if [[ -n "$sdk_path" ]]; then
    build_args+=(--sdk "$sdk_path")
  fi
  swift build "${build_args[@]}"
  BUILD_BINARY="$(swift build "${build_args[@]}" --show-bin-path)/$APP_NAME"

  rm -rf "$APP_BUNDLE"
  mkdir -p "$APP_MACOS" "$APP_RESOURCES"
  cp "$ROOT_DIR/Assets/Orc.icns" "$APP_RESOURCES/Orc.icns"
  cp "$BUILD_BINARY" "$APP_BINARY"
  chmod +x "$APP_BINARY"

  cat >"$INFO_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>$APP_NAME</string>
  <key>CFBundleIdentifier</key>
  <string>$BUNDLE_ID</string>
  <key>CFBundleName</key>
  <string>$APP_NAME</string>
  <key>CFBundleIconFile</key>
  <string>Orc.icns</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>LSMinimumSystemVersion</key>
  <string>$MIN_SYSTEM_VERSION</string>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
  <key>NSCameraUsageDescription</key>
  <string>Mini apps such as Варта use the camera only when you press the button to start it.</string>
  <key>NSMicrophoneUsageDescription</key>
  <string>Orc uses the microphone for dictation, and for mini apps that stream audio, only when you start it.</string>
  <key>NSSpeechRecognitionUsageDescription</key>
  <string>Orc uses speech recognition only when you press Dictate to create task text.</string>
</dict>
</plist>
PLIST

  if command -v codesign >/dev/null 2>&1; then
    codesign --force --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true
  fi
}

open_app() {
  pkill -x "$APP_NAME" >/dev/null 2>&1 || true
  /usr/bin/open -n "$APP_BUNDLE"
}

build_bundle

case "$MODE" in
  --bundle|bundle)
    echo "$APP_BUNDLE"
    ;;
  run)
    open_app
    ;;
  --debug|debug)
    lldb -- "$APP_BINARY"
    ;;
  --logs|logs)
    open_app
    /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\""
    ;;
  --telemetry|telemetry)
    open_app
    /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\""
    ;;
  --verify|verify)
    open_app
    sleep 1
    pgrep -x "$APP_NAME" >/dev/null
    ;;
  *)
    echo "usage: $0 [run|--bundle|--debug|--logs|--telemetry|--verify]" >&2
    exit 2
    ;;
esac
