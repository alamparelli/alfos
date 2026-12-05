#!/usr/bin/env bash
# Fast LOCAL install for alpha dev: archive (Release) -> Developer ID sign ->
# replace /Applications/Alfos.app -> relaunch. NO DMG, NO notarization (neither
# is needed for a same-machine install of a build you just made yourself).
#
# It signs with the SAME "Developer ID Application" identity as release.sh, so
# the code signature (team 3HB4KG375X + bundle be.obsidian-it.alf) is unchanged
# and your TCC / Automation grants survive the swap. For real distribution to
# other machines, use release.sh (Developer ID + notarize + stapled DMG).
#
#   scripts/install-local.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SCHEME="Alfos"
APP_NAME="Alfos"
# Apple Developer Team used for signing; override with the environment variable for a fork
TEAM_ID="${TEAM_ID:-3HB4KG375X}"
DEVID="Developer ID Application: Obsidian It Consulting ($TEAM_ID)"

BUILD_DIR="$ROOT/build/local"
ARCHIVE="$BUILD_DIR/$APP_NAME.xcarchive"
APP="$BUILD_DIR/$APP_NAME.app"

security find-identity -v -p codesigning | grep -q "Developer ID Application" \
  || { echo "✗ no 'Developer ID Application' identity in keychain" >&2; exit 1; }

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

echo "==> archiving (Release)…"
xcodebuild -scheme "$SCHEME" -configuration Release \
  -archivePath "$ARCHIVE" -destination 'generic/platform=macOS' \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  archive | tail -1

# Extract the archived .app and re-sign Developer ID ourselves (same reason as
# release.sh: the App Group entitlement makes -exportArchive demand a profile we
# don't have; for non-sandboxed Developer ID the entitlement is honored from the
# signature alone). Inner code first, app last.
ARCHIVED_APP="$ARCHIVE/Products/Applications/$APP_NAME.app"
[[ -d "$ARCHIVED_APP" ]] || { echo "✗ no app in archive at $ARCHIVED_APP" >&2; exit 1; }
cp -R "$ARCHIVED_APP" "$APP"
rm -f "$APP/Contents/embedded.provisionprofile"

# Embed the two CLI helpers (alfos = harness CLI, alfos-mcp = stdio MCP shim),
# universal, mirrors release.sh. One build with both --arch flags: the Swift 6.4
# toolchain writes every single-arch build to the same .build/out/Products path,
# so two separate builds would overwrite each other and lipo would fail.
echo "==> embedding CLI helpers (alfos, alfos-mcp)…"
mkdir -p "$APP/Contents/Helpers"
for product in alfos alfos-mcp; do
  swift build -c release --product "$product" --arch arm64 --arch x86_64 >/dev/null
  cp "$(swift build -c release --product "$product" --arch arm64 --arch x86_64 --show-bin-path)/$product" "$APP/Contents/Helpers/$product"
done

# Both helpers touch Apple Events / EventKit in-process → automation entitlement.
echo "==> re-signing (Developer ID)…"
for helper in "$APP"/Contents/Helpers/*; do
  codesign --force --options runtime --timestamp \
    --entitlements "$ROOT/AlfosHelper.entitlements" --sign "$DEVID" "$helper"
done

# --- deep re-sign Sparkle.framework (always) ---------------------------------
# Sparkle is embedded as an SPM dependency. Because we re-sign by hand (no
# `xcodebuild -exportArchive`), nothing else signs Sparkle's nested executables
# under our Developer ID + hardened runtime, and notarization rejects the bundle
# otherwise. Sign inside-out, deepest code first, then the framework bundle, so
# each outer seal covers the already-signed inner code. The XPC services ship
# their own sandbox entitlements which MUST survive (--preserve-metadata).
# Layout (Sparkle 2.x): Versions/B/{XPCServices/{Downloader,Installer}.xpc,
# Autoupdate, Updater.app}, with Versions/Current -> B. We glob Versions/* so we
# never depend on the literal "B" and skip anything that isn't present.
SPARKLE_FW="$APP/Contents/Frameworks/Sparkle.framework"
if [ -d "$SPARKLE_FW" ]; then
  echo "==> deep re-signing Sparkle.framework…"
  # a. XPC services - preserve their sandbox entitlements.
  for xpc in "$SPARKLE_FW"/Versions/*/XPCServices/*.xpc; do
    [ -e "$xpc" ] || continue
    codesign --force --options runtime --timestamp \
      --preserve-metadata=entitlements --sign "$DEVID" "$xpc"
  done
  # b. Autoupdate helper.
  for au in "$SPARKLE_FW"/Versions/*/Autoupdate; do
    [ -e "$au" ] || continue
    codesign --force --options runtime --timestamp --sign "$DEVID" "$au"
  done
  # c. Updater.app's inner Mach-O.
  for um in "$SPARKLE_FW"/Versions/*/Updater.app/Contents/MacOS/Updater; do
    [ -e "$um" ] || continue
    codesign --force --options runtime --timestamp --sign "$DEVID" "$um"
  done
  # d. Updater.app bundle.
  for ua in "$SPARKLE_FW"/Versions/*/Updater.app; do
    [ -e "$ua" ] || continue
    codesign --force --options runtime --timestamp --sign "$DEVID" "$ua"
  done
  # e. the framework bundle itself (outermost of the Sparkle subtree).
  codesign --force --options runtime --timestamp --sign "$DEVID" "$SPARKLE_FW"
fi

codesign --force --options runtime --timestamp \
  --entitlements "$ROOT/Alfos.entitlements" \
  --sign "$DEVID" "$APP"
codesign --verify --deep --strict "$APP"

echo "==> installing to /Applications and relaunching…"
osascript -e "tell application \"$APP_NAME\" to quit" >/dev/null 2>&1 || true
pkill -f "$APP_NAME.app/Contents/MacOS/$APP_NAME" 2>/dev/null || true
sleep 1
[ -e "/Applications/$APP_NAME.app" ] && rm -rf "/Applications/$APP_NAME.app"
cp -R "$APP" /Applications/
xattr -dr com.apple.quarantine "/Applications/$APP_NAME.app" 2>/dev/null || true
open "/Applications/$APP_NAME.app"
echo "✓ installed $(defaults read "/Applications/$APP_NAME.app/Contents/Info" CFBundleShortVersionString) ($(defaults read "/Applications/$APP_NAME.app/Contents/Info" CFBundleVersion))"
