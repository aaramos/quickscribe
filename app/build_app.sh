#!/usr/bin/env bash
# Assembles the menu-bar app bundle.
# App display name + bundle id + version live in ONE place:
#   Sources/QuickScribe/AppInfo.swift (displayName, bundleID, version)
# This script extracts them; renaming the app = edit AppInfo.swift, rebuild.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME=$(sed -n 's/.*static let displayName = "\(.*\)"/\1/p' Sources/QuickScribe/AppInfo.swift)
BUNDLE_ID=$(sed -n 's/.*static let bundleID = "\(.*\)"/\1/p' Sources/QuickScribe/AppInfo.swift)
VERSION=$(sed -n 's/.*static let version = "\(.*\)"/\1/p' Sources/QuickScribe/AppInfo.swift)

# Without a certificate every build looks like a new app to macOS. Under the real name and
# id that would throw away the real app's permissions and make macOS ask about its saved
# keys, so such a build is "QuickScribe Test" instead, with its own of each.
# TEST_APP=1 or TEST_APP=0 decides it either way.
CODESIGN_IDENTITY="${CODESIGN_IDENTITY-}"
if [[ -z "$CODESIGN_IDENTITY" || "$CODESIGN_IDENTITY" == "-" ]]; then TEST_APP="${TEST_APP:-1}"; fi
BUILD_OPTS=()
BUILD_DIR=".build"
if [[ "${TEST_APP:-0}" == 1 ]]; then
    APP_NAME="QuickScribe Test"       # AppInfo.swift has the same pair
    BUNDLE_ID="local.quickscribe.test"
    BUILD_DIR=".build/test-app"
    BUILD_OPTS=(--scratch-path "$BUILD_DIR" -Xswiftc -DQUICKSCRIBE_TEST)
fi
[[ -n "$APP_NAME" && -n "$BUNDLE_ID" && -n "$VERSION" ]] || { echo "FATAL: could not read name/bundle id/version from AppInfo.swift" >&2; exit 1; }

# The build number counts the commits behind this source, so every release build
# has a larger one; the short commit names the exact source. A "+" marks a build
# made with uncommitted changes. Outside a git checkout both fall back plainly.
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 0)
COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
if [[ "$COMMIT" != unknown ]] && ! git diff --quiet HEAD -- . 2>/dev/null; then COMMIT="$COMMIT+"; fi

echo "==> swift build -c release"
swift build -c release --product QuickScribe ${BUILD_OPTS[@]+"${BUILD_OPTS[@]}"}

BIN="$BUILD_DIR/release/QuickScribe"
APP="build/${APP_NAME}.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RES="$CONTENTS/Resources"

echo "==> assembling $APP"
# Kill any previous instance of THIS bundle BEFORE swapping it: a stale running
# app with a dead tap next to a fresh build is exactly the "hotkeys don't
# work" ghost. Match the full bundle path, never the bare name — this app and
# the original QuickScribe share an executable name, and a name match once
# killed a live original install during a rebuild.
STALE=$(pgrep -f -- "$PWD/$APP/Contents/MacOS/" || true)
if [[ -n "$STALE" ]]; then
    echo "==> killing stale instance(s) of this build: $(echo "$STALE" | tr '\n' ' ')"
    echo "$STALE" | xargs kill || true
    sleep 1
fi
rm -rf "$APP"
mkdir -p "$MACOS" "$RES"
cp "$BIN" "$MACOS/$APP_NAME"
# The linker records where each object file was built, home folder included. Drop those.
strip -S "$MACOS/$APP_NAME" 2>/dev/null
chmod +x "$MACOS/$APP_NAME"

# The app icon: Resources/QuickScribe.iconset (the ten PNG sizes macOS wants) becomes
# AppIcon.icns inside the bundle. Without it Finder, the Dock and System Settings show
# a blank generic icon.
echo "==> app icon"
iconutil -c icns "Resources/QuickScribe.iconset" -o "$RES/AppIcon.icns"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>              <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>      <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>       <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>       <string>${BUNDLE_ID}</string>
    <key>CFBundleIconFile</key>         <string>AppIcon</string>
    <key>CFBundlePackageType</key>      <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>${VERSION}</string>
    <key>CFBundleVersion</key>          <string>${BUILD}</string>
    <key>QuickScribeCommit</key>        <string>${COMMIT}</string>
    <key>LSMinimumSystemVersion</key>   <string>27.0</string>
    <key>LSUIElement</key>              <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>${APP_NAME} listens while you hold the hotkey. Your voice is turned into text on this Mac, or at the address you set in Settings if you switch speech to a custom service.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>${APP_NAME} uses Apple's on-device speech recognition to turn your voice into text.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>${APP_NAME} pastes dictated text into the app you are using.</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>${APP_NAME} reaches the speech and cleanup service you set in Settings, which may live on this Mac or your local network.</string>
    <key>NSLocationUsageDescription</key>
    <string>${APP_NAME} uses your location when you ask location-aware questions like local weather or time.</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key> <true/>
        <key>NSExceptionDomains</key>
        <dict>
            <key>ts.net</key>
            <dict>
                <key>NSIncludesSubdomains</key> <true/>
                <key>NSExceptionAllowsInsecureHTTPLoads</key> <true/>
            </dict>
        </dict>
    </dict>
</dict>
</plist>
PLIST

# Ad-hoc by default, so a build carries nobody's name. Every ad-hoc rebuild loses the
# permissions given to QuickScribe Test. To keep them while developing, use TEST_APP=1
# with CODESIGN_IDENTITY set to a signing certificate of your own.
ENT_FILE="$(mktemp).entitlements"
cat > "$ENT_FILE" <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.device.audio-input</key> <true/>
    <key>com.apple.security.automation.apple-events</key> <true/>
    <key>com.apple.security.network.client</key> <true/>
    <key>com.apple.security.personal-information.location</key> <true/>
</dict>
</plist>
ENT

# A Developer ID build is one Apple will notarise, and Apple notarises only an app
# signed with the hardened runtime and a timestamp from Apple's server (which needs the
# network). Every other build stays as it was. HARDENED_RUNTIME=1 forces both on with
# any certificate, to try the app under the hardened runtime before a release.
SIGN_OPTS=()
case "$CODESIGN_IDENTITY" in
    "Developer ID Application"*) HARDENED_RUNTIME=1 ;;
esac
if [[ "${HARDENED_RUNTIME:-0}" == 1 ]]; then
    [[ -n "$CODESIGN_IDENTITY" && "$CODESIGN_IDENTITY" != "-" ]] \
        || { echo "FATAL: the hardened runtime build needs a signing certificate, not ad-hoc" >&2; exit 1; }
    SIGN_OPTS=(--options runtime --timestamp)
fi

echo "==> codesign (${CODESIGN_IDENTITY:-ad-hoc}${SIGN_OPTS[*]:+, hardened runtime, timestamped})"
codesign --force --entitlements "$ENT_FILE" ${SIGN_OPTS[@]+"${SIGN_OPTS[@]}"} \
    -s "${CODESIGN_IDENTITY:-"-"}" "$APP"
rm -f "$ENT_FILE"

echo "==> built: $(cd build && pwd)/${APP_NAME}.app (version ${VERSION}, build ${BUILD}, ${COMMIT})"
codesign -dv "$APP" 2>&1 | sed -n '1,4p'
