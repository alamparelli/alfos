#!/usr/bin/env bash
# Build -> sign (Developer ID) -> notarize -> staple -> DMG, then optionally
# install locally and/or publish to GitHub. Run from the repo root:
#   scripts/release.sh [version]            build the notarized DMG only
#   scripts/release.sh --install            ... + deploy to /Applications
#   scripts/release.sh --publish            ... + DRAFT GitHub Release (DMG, Sparkle zip
#                                               and appcast.xml as assets)
#   scripts/release.sh --publish-now        ... same, and also PUBLISH the release
#   scripts/release.sh --deploy             ... + both (install + publish)
#
# Everything runs LOCALLY: the Developer ID cert stays in your login keychain,
# so there are no secrets in GitHub and no Actions minutes.
#
# Requires:
#   • "Developer ID Application: Obsidian It Consulting" in the login keychain.
#   • create-dmg            → brew install create-dmg
#   • gh (authenticated)    → gh auth login
#   • Notarization credentials, EITHER:
#       (a) a local .env (gitignored) with APPLE_ID + APP_PASSWORD - same
#           account-level app-specific password; or
#       (b) a notarytool keychain profile: NOTARY_PROFILE=<name> scripts/release.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SCHEME="Alfos"
APP_NAME="Alfos"
# Apple Developer Team used for signing; override with the environment variable for a fork
TEAM_ID="${TEAM_ID:-3HB4KG375X}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

# Load .env (APPLE_ID, APP_PASSWORD) if present - parsed line by line, no `source`.
if [[ -f "$ROOT/.env" ]]; then
  while IFS='=' read -r key value; do
    [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    value="${value%\"}"; value="${value#\"}"
    export "$key=$value"
  done < "$ROOT/.env"
fi

# Pick the notarytool auth: Apple-ID creds (.env) take priority, else a profile.
if [[ -n "${APPLE_ID:-}" && -n "${APP_PASSWORD:-}" ]]; then
  NOTARY_AUTH=(--apple-id "$APPLE_ID" --team-id "$TEAM_ID" --password "$APP_PASSWORD")
elif [[ -n "$NOTARY_PROFILE" ]]; then
  NOTARY_AUTH=(--keychain-profile "$NOTARY_PROFILE")
else
  echo "✗ no notarization credentials: add APPLE_ID + APP_PASSWORD to .env, or pass NOTARY_PROFILE=<name>" >&2
  exit 1
fi
BUILD_DIR="$ROOT/build/release"
ARCHIVE="$BUILD_DIR/$APP_NAME.xcarchive"
EXPORT_DIR="$BUILD_DIR/export"
APP="$EXPORT_DIR/$APP_NAME.app"

# Post-build steps are opt-in. By default the script stops at the local notarized
# DMG. Flags (composable):
#   --install   install the app into /Applications and relaunch it (deploy local)
#   --publish   create a DRAFT GitHub Release on this repo with the DMG, the Sparkle
#               zip and appcast.xml as assets (GitHub Releases is the Sparkle host)
#   --publish-now  like --publish, and also publish the release (draft=false);
#               implies --publish
#   --deploy    shorthand for --install --publish
#   --dev       build + install the DEBUG dogfood build as a DISTINCT app,
#               "AlfosDev" (be.obsidian-it.alfdev), so it coexists with the prod
#               "Alfos". It embeds DEBUG helpers. Skips DMG + notarization + the prod
#               Info.plist injection. Implies --install.
# Env equivalents: INSTALL=1, PUBLISH=1, PUBLISH_NOW=1, DEV=1.
PUBLISH="${PUBLISH:-0}"
INSTALL="${INSTALL:-0}"
PUBLISH_NOW="${PUBLISH_NOW:-0}"
DEV="${DEV:-0}"
ARGS=()
for a in "$@"; do
  case "$a" in
    --publish) PUBLISH=1 ;;
    --publish-now) PUBLISH=1; PUBLISH_NOW=1 ;;
    --install) INSTALL=1 ;;
    --deploy)  INSTALL=1; PUBLISH=1 ;;
    --dev)     DEV=1; INSTALL=1 ;;
    *) ARGS+=("$a") ;;
  esac
done
set -- "${ARGS[@]+"${ARGS[@]}"}"
# PUBLISH_NOW=1 from the environment implies --publish too.
[[ "$PUBLISH_NOW" == 1 ]] && PUBLISH=1
[[ "$DEV" == 1 && "$PUBLISH" == 1 ]] && { echo "✗ --dev and --publish are mutually exclusive (the dev build has no DMG and a different bundle)" >&2; exit 1; }

# DEBUG (dev dogfood) vs Release (distribution). DEV skips notarization + DMG +
# the prod Info.plist injection: the dogfood DEBUG build must not point at the
# prod appcast (auto-update would replace it with the prod app). It also builds a DISTINCT app,
# "AlfosDev" / be.obsidian-it.alfdev, so it coexists with the prod "Alfos" and
# you can run both side by side. Same Developer ID team, same be.obsidian-it.alf.looper
# launchd labels and the same ~/alfos, so automations never double-run; the
# helper identity ("alfos") is unchanged, so the automations keep their TCC grants
# (only AlfosDev.app's own cockpit actions prompt fresh on first launch).
CONFIG="Release"
ARTIFACT_NAME="$APP_NAME"      # the .app + bundle name produced and installed
DEV_BUNDLE_ID="be.obsidian-it.alfdev"
if [[ "$DEV" == 1 ]]; then
  CONFIG="Debug"
  ARTIFACT_NAME="AlfosDev"
fi
# We build the normal "Alfos" target (a global PRODUCT_NAME override would also
# rename every SPM resource bundle and break the archive). The dev REBRAND to
# AlfosDev / be.obsidian-it.alfdev happens post-extraction (rename the bundle +
# patch CFBundleIdentifier/CFBundleName), keeping CFBundleExecutable = Alfos.
APP="$EXPORT_DIR/$ARTIFACT_NAME.app"   # overrides the default set above

# Version: arg overrides; else read MARKETING_VERSION from the project.
VERSION="${1:-}"
if [[ -z "$VERSION" ]]; then
  VERSION="$(xcodebuild -scheme "$SCHEME" -showBuildSettings 2>/dev/null \
    | awk -F' = ' '/ MARKETING_VERSION =/{print $2; exit}')"
fi
[[ -n "$VERSION" ]] || { echo "✗ could not determine version" >&2; exit 1; }
TAG="v$VERSION"
DMG="$BUILD_DIR/$APP_NAME-$VERSION.dmg"

echo "==> Alfos release $TAG"

# --- preflight ---------------------------------------------------------------
command -v create-dmg >/dev/null || { echo "✗ create-dmg missing (brew install create-dmg)" >&2; exit 1; }
[[ "$PUBLISH" == 1 ]] && { command -v gh >/dev/null || { echo "✗ gh missing (needed for --publish)" >&2; exit 1; }; }
[[ "$PUBLISH" == 1 ]] && { gh auth status >/dev/null 2>&1 || { echo "✗ gh not authenticated (run: gh auth login)" >&2; exit 1; }; }
# The Sparkle dialog shows the CHANGELOG section of this version (embedded in the
# appcast), so a release without one fails here, before the long build.
NOTES_HTML=""
if [[ "$PUBLISH" == 1 ]]; then
  NOTES_HTML="$("$ROOT/scripts/release-notes.sh" "$VERSION")" || exit 1
fi
security find-identity -v -p codesigning | grep -q "Developer ID Application" \
  || { echo "✗ no 'Developer ID Application' identity in keychain" >&2; exit 1; }
xcrun notarytool history "${NOTARY_AUTH[@]}" >/dev/null 2>&1 \
  || { echo "✗ notarization credentials rejected (check APPLE_ID/APP_PASSWORD or NOTARY_PROFILE)" >&2; exit 1; }

if [[ -n "$(git status --porcelain)" ]]; then
  echo "⚠  working tree is dirty - the build will reflect uncommitted changes."
fi

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

# --- build number (Phase 1bis, always) ---------------------------------------
# Monotonic CFBundleVersion derived from commit count - no committed file, no
# state to keep in sync. This is the value Sparkle compares across releases
# (sparkle:version in the appcast item). MARKETING_VERSION stays the human
# shortVersionString; this BUILD is the machine ordinal.
# The +1000 offset keeps Sparkle ordering monotonic across the repo split: the
# pre-0.4 private history had 69 commits (0.3.29 shipped as build 69) and the
# public repo restarts its commit count, so 0.4.0 must still compare higher.
BUILD=$((1000 + $(git rev-list --count HEAD)))
[[ -n "$BUILD" ]] || { echo "✗ could not compute build number (git rev-list)" >&2; exit 1; }
echo "==> build number: $BUILD (CFBundleVersion / sparkle:version)"

# --- archive -----------------------------------------------------------------
echo "==> archiving ($CONFIG)…"
xcodebuild -scheme "$SCHEME" -configuration "$CONFIG" \
  -archivePath "$ARCHIVE" -destination 'generic/platform=macOS' \
  CURRENT_PROJECT_VERSION="$BUILD" \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  archive | tail -1

# --- extract + re-sign Developer ID ------------------------------------------
# We DON'T use `xcodebuild -exportArchive`: the App Group entitlement
# (group.be.obsidian-it.alf, on the app) makes it demand a Developer ID
# provisioning profile we don't have. For non-sandboxed Developer ID direct
# distribution the entitlement is honored at runtime from the signature alone,
# so we pull the archived .app and re-sign it ourselves, inner code first.
echo "==> extracting app from archive…"
ARCHIVED_APP="$ARCHIVE/Products/Applications/$APP_NAME.app"   # always built as "Alfos"
[[ -d "$ARCHIVED_APP" ]] || { echo "✗ no app in archive at $ARCHIVED_APP" >&2; exit 1; }
mkdir -p "$EXPORT_DIR"
rm -rf "$APP"
cp -R "$ARCHIVED_APP" "$APP"   # cp renames Alfos.app -> AlfosDev.app in dev mode
rm -f "$APP/Contents/embedded.provisionprofile"   # dev profile - irrelevant for Developer ID

# Dev rebrand: give the dogfood build a DISTINCT identity so it coexists with the
# prod "Alfos". Bundle dir is already AlfosDev.app (the cp above); flip the id +
# display name, keep CFBundleExecutable = Alfos (the Mach-O is MacOS/Alfos). The
# re-sign below seals it as be.obsidian-it.alfdev.
if [[ "$DEV" == 1 ]]; then
  plutil -replace CFBundleIdentifier -string "$DEV_BUNDLE_ID" "$APP/Contents/Info.plist"
  plutil -replace CFBundleName -string "$ARTIFACT_NAME" "$APP/Contents/Info.plist"
fi

# Embed the two CLI helpers, universal so the DMG runs on Intel + Apple Silicon:
#   • alfos: the harness CLI. launchd `auto-run` + tool automations exec it;
#                  the cockpit resolves it at Contents/Helpers/alfos (alfosBinaryForLaunchd).
#   • alfos-mcp: the stdio MCP shim. MCP clients (Claude Desktop / Codex / Gemini)
#                  exec it directly; the cockpit resolves it at Contents/Helpers/alfos-mcp
#                  (MCPSetup.bundledShimPath). Self-contained: same HarnessRunner as the
#                  CLI, no socket, no running app required.
echo "==> embedding CLI helpers (alfos, alfos-mcp)…"
DEVID="Developer ID Application: Obsidian It Consulting ($TEAM_ID)"
mkdir -p "$APP/Contents/Helpers"
for product in alfos alfos-mcp; do
  if [[ "$DEV" == 1 ]]; then
    # Local dogfood: a single debug build for THIS Mac's arch is enough.
    swift build --product "$product" >/dev/null
    cp "$(swift build --product "$product" --show-bin-path)/$product" "$APP/Contents/Helpers/$product"
  else
    swift build -c release --product "$product" --arch arm64 --arch x86_64 >/dev/null
    cp "$(swift build -c release --product "$product" --arch arm64 --arch x86_64 --show-bin-path)/$product" "$APP/Contents/Helpers/$product"
  fi
done

# Re-sign every nested executable with Developer ID + hardened runtime (required
# for notarization), then the app itself (outer-last so its seal covers them).
# Both helpers route harness Tools that touch Apple Events / EventKit in-process,
# so under hardened runtime they both need the automation entitlement.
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

# --- inject Sparkle config into Info.plist (RELEASE only) ---
# The DEBUG (dev) build must NOT
# point at the prod appcast (auto-update would replace the dogfood build with the
# prod app), so we only inject for Release.
#   - SUPublicEDKey / SUFeedURL: GENERATE_INFOPLIST_FILE=YES drops them; bake in
#     for a self-describing bundle (UpdaterManager also sets the feed at runtime).
#     The feed is the appcast.xml asset of the latest GitHub Release.
if [[ "$DEV" == 0 ]]; then
  plutil -replace SUPublicEDKey -string "W3mNnQqfB8IIM57ohHilOCePpXEeMhXjjmmsKtLgRN8=" "$APP/Contents/Info.plist"
  plutil -replace SUFeedURL -string "https://github.com/alamparelli/alfos/releases/latest/download/appcast.xml" "$APP/Contents/Info.plist"
fi

# Re-sign every nested executable above, then the app itself (outer-last so its
# seal covers them and the modified Info.plist).
codesign --force --options runtime --timestamp \
  --entitlements "$ROOT/Alfos.entitlements" \
  --sign "$DEVID" "$APP"
codesign --verify --deep --strict "$APP"

# --- DMG + notarize (RELEASE only) -------------------------------------------
# The dev dogfood build runs locally from /Applications, no DMG, no Gatekeeper
# ticket needed (a Developer ID + hardened-runtime app the owner built launches
# fine on its own machine).
if [[ "$DEV" == 0 ]]; then
  echo "==> building DMG…"
  create-dmg \
    --volname "$APP_NAME $VERSION" \
    --app-drop-link 480 0 \
    --icon "$APP_NAME.app" 160 0 \
    --window-size 640 360 \
    --no-internet-enable \
    "$DMG" "$APP" >/dev/null
  codesign --force --timestamp --sign "$DEVID" "$DMG"   # sign the wrapper too

  # --- notarize + staple (the DMG carries the ticket for offline Gatekeeper) --
  echo "==> notarizing (this waits for Apple)…"
  xcrun notarytool submit "$DMG" "${NOTARY_AUTH[@]}" --wait
  echo "==> stapling…"
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG" 2>&1 | tail -1
fi

# --- Sparkle update artifact: zip + appcast (built for --publish) -------------
# Auto-updates ship a zip, not the DMG: zip extraction doesn't touch hdiutil,
# avoiding the macOS-beta hdiutil bug at update time. The DMG remains the
# first-install download. Order is load-bearing: the app's cdhash was notarized
# via the DMG, so we staple the *app* now (after notarization), then zip + sign
# the stapled app. Signing the zip AFTER notarization makes the EdDSA cover the
# exact bytes a client downloads.
if [[ "$PUBLISH" == 1 ]]; then
  echo "==> stapling exported app (cdhash notarized via DMG)…"
  xcrun stapler staple "$APP" 2>&1 | tail -1 || \
    echo "  (app staple warned - non-fatal; the notarization ticket lives in the DMG)"

  ZIP="$BUILD_DIR/$APP_NAME-$VERSION.zip"
  echo "==> zipping app for Sparkle…"
  ( cd "$EXPORT_DIR" && rm -f "$ZIP" && zip -ro --symlinks "$ZIP" "$APP_NAME.app" >/dev/null )
  echo "  zip -> $ZIP ($(du -h "$ZIP" | cut -f1))"

  # Discover the Sparkle sign_update tool in the resolved SPM artifacts (the
  # DerivedData path is machine-specific). Skip the old_dsa_scripts variant via
  # head -1 on the canonical bin/ result.
  SIGN_UPDATE="$(find "$HOME/Library/Developer/Xcode/DerivedData"/Alfos-*/SourcePackages/artifacts -path '*sparkle*' -name sign_update -print -quit 2>/dev/null || true)"
  [[ -n "$SIGN_UPDATE" && -x "$SIGN_UPDATE" ]] || {
    echo "✗ sign_update not found under DerivedData/Alfos-*/SourcePackages/artifacts" >&2
    echo "  (build the app once so Xcode resolves the Sparkle SPM artifacts, then retry)" >&2
    exit 1
  }
  # The 'alfos' Keychain account holds Alfos's EdDSA private key; the DEFAULT
  # account is another app's key, so --account alfos is mandatory.
  echo "==> signing zip with Sparkle EdDSA (account: alfos)…"
  SIG_LINE="$("$SIGN_UPDATE" --account alfos "$ZIP")"
  EDDSA_SIG="$(echo "$SIG_LINE" | grep -o 'sparkle:edSignature="[^"]*"' || true)"
  ZIP_LENGTH="$(echo "$SIG_LINE" | grep -o 'length="[^"]*"' || true)"
  [[ -n "$EDDSA_SIG" && -n "$ZIP_LENGTH" ]] || { echo "✗ sign_update produced no signature: $SIG_LINE" >&2; exit 1; }

  # Fresh single-item appcast: GitHub Releases is the only host, one <item> per
  # release (the feed is the latest release's appcast.xml asset, so no history).
  echo "==> generating appcast.xml…"
  PUBDATE="$(LC_ALL=C date '+%a, %d %b %Y %H:%M:%S %z')"
  ENCLOSURE_URL="https://github.com/alamparelli/alfos/releases/download/$TAG/$(basename "$ZIP")"
  cat > "$BUILD_DIR/appcast.xml" <<APPCAST_EOF
<?xml version="1.0" standalone="yes"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
    <channel>
        <title>$APP_NAME</title>
        <item>
            <title>$VERSION</title>
            <pubDate>$PUBDATE</pubDate>
            <sparkle:version>$BUILD</sparkle:version>
            <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
            <description><![CDATA[
$NOTES_HTML
            ]]></description>
            <enclosure url="$ENCLOSURE_URL" $EDDSA_SIG $ZIP_LENGTH type="application/octet-stream" />
        </item>
    </channel>
</rss>
APPCAST_EOF
  echo "  wrote appcast.xml for $VERSION (build $BUILD)"
fi

# --- distribution ------------------------------------------------------------
if [[ "$DEV" == 1 ]]; then
  echo "✓ dev (DEBUG) build ready -> $APP"
else
  echo "✓ notarized DMG ready -> $DMG"
fi

# --install: deploy locally. Quit the running app, replace /Applications/Alfos.app
# with the freshly notarized build, clear quarantine, relaunch. Launching it also
# re-syncs the launchd automations to the new bundle path.
if [[ "$INSTALL" == 1 ]]; then
  echo "==> installing /Applications/$ARTIFACT_NAME.app and relaunching..."
  osascript -e "tell application \"$ARTIFACT_NAME\" to quit" >/dev/null 2>&1 || true
  pkill -f "$ARTIFACT_NAME.app/Contents/MacOS/$ARTIFACT_NAME" 2>/dev/null || true
  sleep 1
  [ -e "/Applications/$ARTIFACT_NAME.app" ] && rm -rf "/Applications/$ARTIFACT_NAME.app"
  if [[ "$DEV" == 1 ]]; then
    # No DMG in dev mode, copy the signed exported app straight over.
    cp -R "$APP" "/Applications/$ARTIFACT_NAME.app"
  else
    MP="$(hdiutil attach "$DMG" -nobrowse -readonly 2>/dev/null | sed -n 's/.*\(\/Volumes\/.*\)$/\1/p')"
    cp -R "$MP/$ARTIFACT_NAME.app" /Applications/
    hdiutil detach "$MP" >/dev/null 2>&1 || true
  fi
  xattr -dr com.apple.quarantine "/Applications/$ARTIFACT_NAME.app" 2>/dev/null || true
  open "/Applications/$ARTIFACT_NAME.app"
  echo "  installed $ARTIFACT_NAME $(defaults read "/Applications/$ARTIFACT_NAME.app/Contents/Info" CFBundleShortVersionString)"
fi

# --publish: create a DRAFT GitHub Release on this repo with the DMG (first-install
# download), the Sparkle zip and appcast.xml (auto-update feed) as assets. The
# release stays a draft until --publish-now (or PUBLISH_NOW=1), because the baked-in
# feed URL (releases/latest/download) only serves published releases.
if [[ "$PUBLISH" == 1 ]]; then
  NOTES="Alfos $VERSION - automated local build (Developer ID, notarized)."
  if gh release view "$TAG" >/dev/null 2>&1; then
    echo "==> release $TAG exists - uploading assets..."
  else
    echo "==> creating draft release $TAG..."
    gh release create "$TAG" --draft --title "$APP_NAME $VERSION" --notes "$NOTES"
  fi
  gh release upload "$TAG" "$DMG" "$ZIP" "$BUILD_DIR/appcast.xml" --clobber
  if [[ "$PUBLISH_NOW" == 1 ]]; then
    echo "==> publishing release $TAG..."
    gh release edit "$TAG" --draft=false
  fi
  RELEASE_URL="$(gh release view "$TAG" --json url -q .url)"
  echo "✓ release -> $RELEASE_URL"
  if [[ "$(gh release view "$TAG" --json isDraft -q .isDraft)" == "true" ]]; then
    echo "  $TAG is a DRAFT: Sparkle clients will not see it yet."
    echo "  Publish it with: gh release edit $TAG --draft=false (or rerun with --publish-now)"
  fi
fi

# `if`, not `[[ ]] && echo`: as the script's last statement a false `[[ ]]`
# would make it exit 1 even though the build succeeded (any flag set → false).
if [[ "$INSTALL" == 0 && "$PUBLISH" == 0 ]]; then
  echo "  (no --install / --publish: DMG is local only. Use --deploy for both.)"
fi
