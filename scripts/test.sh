#!/usr/bin/env bash
# `swift test` on this toolchain fails to link with "library 'Testing' not
# found": SPM's generated test runner references Swift Testing's entry point
# even for pure-XCTest suites, but plain `swift test` (unlike `xcodebuild`)
# doesn't add the platform Developer/Library/Frameworks search path where
# Testing.framework actually lives. Adding it here fixes the link for both
# swiftc and the linker. Forwards any extra args (e.g. --filter SomeTest).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

FRAMEWORKS="$(xcrun --sdk macosx --show-sdk-platform-path)/Developer/Library/Frameworks"

exec swift test \
  -Xswiftc -F -Xswiftc "$FRAMEWORKS" \
  -Xlinker -F -Xlinker "$FRAMEWORKS" \
  "$@"
