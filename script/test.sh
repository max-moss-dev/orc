#!/usr/bin/env bash
set -euo pipefail

# Command Line Tools ship Swift Testing outside the default search path and lack the macOS 27 SwiftUIMacros.
SDK="${ORC_SWIFT_SDK:-$(xcode-select -p)/SDKs/MacOSX26.5.sdk}"
FRAMEWORKS="$(xcode-select -p)/Library/Developer/Frameworks"
cd "$(dirname "${BASH_SOURCE[0]}")/.."
swift test --build-system native --sdk "$SDK" \
  -Xswiftc -F"$FRAMEWORKS" -Xlinker -F"$FRAMEWORKS" -Xlinker -rpath -Xlinker "$FRAMEWORKS" "$@"
