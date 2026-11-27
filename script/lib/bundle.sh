# Shared bundle assembly for build_and_run.sh and release.sh. Source it, do not run it.
# Expects ROOT_DIR to be set by the caller.

APP_NAME="Orc"
BUNDLE_ID="ai.orc.pm"
MIN_SYSTEM_VERSION="13.0"
RELEASES_REPO="${ORC_RELEASES_REPO:-max-moss-dev/orc-releases}"
FEED_URL="https://github.com/$RELEASES_REPO/releases/latest/download/appcast.xml"
SPARKLE_KEY_FILE="$ROOT_DIR/script/sparkle_public_key.txt"
SPARKLE_FRAMEWORK="$ROOT_DIR/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
SPARKLE_BIN="$ROOT_DIR/.build/artifacts/sparkle/Sparkle/bin"

app_version() { tr -d '[:space:]' <"$ROOT_DIR/VERSION"; }
build_number() {
  if [[ -n "${ORC_BUILD_NUMBER:-}" ]]; then
    [[ "$ORC_BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]] || { echo "ORC_BUILD_NUMBER must be a positive integer." >&2; return 1; }
    printf '%s\n' "$ORC_BUILD_NUMBER"
  else
    git -C "$ROOT_DIR" rev-list --count HEAD
  fi
}

# Prints the real key, or nothing while the file is missing or still the placeholder.
sparkle_public_key() {
  [[ -f "$SPARKLE_KEY_FILE" ]] || return 0
  local key
  key="$(tr -d '[:space:]' <"$SPARKLE_KEY_FILE")"
  [[ -n "$key" && "$key" != "PLACEHOLDER_RUN_RELEASE_INIT_KEYS" ]] && printf '%s' "$key"
  return 0
}

# The current Command Line Tools macOS 27 SDK lacks SwiftUIMacros.
# Prefer the compatible SDK when available; allow an explicit override.
# Sets SDK_ARGS (possibly empty).
resolve_sdk_args() {
  SDK_ARGS=()
  local sdk_path="${ORC_SWIFT_SDK:-}"
  local compatible_sdk
  compatible_sdk="$(xcode-select -p)/SDKs/MacOSX26.5.sdk"
  if [[ -z "$sdk_path" && -d "$compatible_sdk" ]]; then
    sdk_path="$compatible_sdk"
  fi
  if [[ -n "$sdk_path" ]]; then
    SDK_ARGS=(--sdk "$sdk_path")
  fi
}

write_info_plist() {
  local plist="$1" sparkle_keys="" key
  key="$(sparkle_public_key)"
  if [[ -n "$key" ]]; then
    sparkle_keys="  <key>SUFeedURL</key>
  <string>$FEED_URL</string>
  <key>SUPublicEDKey</key>
  <string>$key</string>"
  fi
  cat >"$plist" <<PLIST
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
  <key>CFBundleShortVersionString</key>
  <string>$(app_version)</string>
  <key>CFBundleVersion</key>
  <string>$(build_number)</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.productivity</string>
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
  <key>SUEnableAutomaticChecks</key>
  <true/>
  <key>SUScheduledCheckInterval</key>
  <integer>86400</integer>
$sparkle_keys
</dict>
</plist>
PLIST
}

# assemble_bundle <app_bundle> <built_binary>
# Lays out Orc.app (Info.plist, icon, binary, Sparkle.framework) and ad-hoc signs it inside-out.
assemble_bundle() {
  local bundle="$1" binary="$2"
  local contents="$bundle/Contents"
  local fw="$contents/Frameworks/Sparkle.framework"

  [[ -d "$SPARKLE_FRAMEWORK" ]] || { echo "Sparkle.framework not found at $SPARKLE_FRAMEWORK (run swift build first)" >&2; return 1; }

  rm -rf "$bundle"
  mkdir -p "$contents/MacOS" "$contents/Resources" "$contents/Frameworks"
  cp "$ROOT_DIR/Assets/Orc.icns" "$contents/Resources/Orc.icns"
  cp "$binary" "$contents/MacOS/$APP_NAME"
  chmod +x "$contents/MacOS/$APP_NAME"
  write_info_plist "$contents/Info.plist"

  # The file editor's Monaco (downloaded once into Vendor/) and the page that hosts it.
  "$ROOT_DIR/script/vendor_monaco.sh"
  mkdir -p "$contents/Resources/monaco"
  ditto "$ROOT_DIR/Vendor/monaco" "$contents/Resources/monaco"
  cp "$ROOT_DIR/Assets/monaco-editor.html" "$contents/Resources/monaco/editor.html"
  cp "$ROOT_DIR/Assets/orc-components.html" "$contents/Resources/orc-components.html"

  mkdir -p "$contents/Resources/MiniApps"
  ditto "$ROOT_DIR/MiniApps/media-library" "$contents/Resources/MiniApps/media-library"
  rm -rf "$contents/Resources/MiniApps/media-library/.git"

  # ditto keeps the framework's symlinks. Orc is not sandboxed, so Sparkle's XPC services
  # are not needed (https://sparkle-project.org/documentation/sandboxing/); headers are build-time only.
  ditto "$SPARKLE_FRAMEWORK" "$fw"
  rm -rf "$fw/Versions/B/XPCServices" "$fw/XPCServices" \
         "$fw/Versions/B/Headers" "$fw/Headers" \
         "$fw/Versions/B/PrivateHeaders" "$fw/PrivateHeaders" \
         "$fw/Versions/B/Modules" "$fw/Modules"

  # Ad-hoc signing unless SIGN_IDENTITY names a Developer ID; then the hardened runtime and a secure timestamp
  # are on, which notarization requires. Innermost first.
  local target out identity="${SIGN_IDENTITY:--}" flags=()
  [[ "$identity" != "-" ]] && flags=(--options runtime --timestamp)
  for target in "$fw/Versions/B/Autoupdate" "$fw/Versions/B/Updater.app" "$fw" "$bundle"; do
    out="$(codesign --force --sign "$identity" ${flags[@]+"${flags[@]}"} "$target" 2>&1)" || { echo "$out" >&2; return 1; }
  done
}
