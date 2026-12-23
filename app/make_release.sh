#!/usr/bin/env bash
# Builds everything a release publishes, and checks it, but publishes nothing:
#   build/QuickScribe.dmg   the drag-to-Applications disk image, for first installs
#   build/QuickScribe.zip   the signed app, zipped, for the in-app installer
#
# The in-app installer accepts a download only when the new app meets the running
# app's own designated requirement: this bundle id, signed by the same certificate
# (for a Developer ID build: by the same Apple developer team). So a release must be
# signed with the release identity, never ad-hoc, and this script refuses to build one
# that is not. See RELEASING.md for the whole release.
#
#   CODESIGN_IDENTITY   the signing identity. Default: the "Developer ID Application"
#                       certificate in the keychain; the build stops when there is none.
#                       Name "QuickScribe Release" to build the old self-made way.
#   NOTARY_PROFILE      the notarytool keychain profile holding the Apple login
#                       (default "quickscribe-notary"; RELEASING.md says how to make it)
#
# A Developer ID release is notarised by Apple and stapled, app and disk image both,
# so it opens on any Mac without the Open Anyway step, even offline.
set -euo pipefail
cd "$(dirname "$0")"

if [[ -z "${CODESIGN_IDENTITY:-}" ]]; then
    CODESIGN_IDENTITY=$(security find-identity -v -p codesigning \
        | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | head -1)
    [[ -n "$CODESIGN_IDENTITY" ]] || {
        echo "FATAL: no Developer ID Application certificate in the keychain." >&2
        echo "       Create one (RELEASING.md, \"Once per Mac\"), or name the self-made one:" >&2
        echo "       CODESIGN_IDENTITY=\"QuickScribe Release\" ./make_release.sh" >&2
        exit 1; }
fi
export CODESIGN_IDENTITY
[[ "$CODESIGN_IDENTITY" != "-" ]] || { echo "FATAL: a release cannot be ad-hoc signed" >&2; exit 1; }
NOTARY_PROFILE="${NOTARY_PROFILE:-quickscribe-notary}"

APP_NAME=$(sed -n 's/.*static let displayName = "\(.*\)"/\1/p' Sources/QuickScribe/AppInfo.swift)
BUNDLE_ID=$(sed -n 's/.*static let bundleID = "\(.*\)"/\1/p' Sources/QuickScribe/AppInfo.swift)
VERSION=$(sed -n 's/.*static let version = "\(.*\)"/\1/p' Sources/QuickScribe/AppInfo.swift)
APP="build/${APP_NAME}.app"
ZIP="build/${APP_NAME// /-}.zip"
DMG="build/${APP_NAME// /-}.dmg"

case "$CODESIGN_IDENTITY" in
    "Developer ID Application"*) NOTARIZE=1 ;;
    *) NOTARIZE=0 ;;
esac

CHECK=$(mktemp -d)
trap 'rm -rf "${CHECK:?}"' EXIT

# Sends one file to Apple and waits for the verdict. notarytool can exit 0 for a
# submission Apple turned down, so the verdict is read from its answer.
notarize() {
    local out
    out=$(xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1) || { echo "$out" >&2; exit 1; }
    echo "$out" | sed -nE 's/^ *(id|status): /    \1: /p' | tail -2
    [[ "$out" == *"status: Accepted"* ]] || {
        echo "FATAL: Apple did not notarise $1. For the reasons:" >&2
        echo "       xcrun notarytool log <id above> --keychain-profile \"$NOTARY_PROFILE\"" >&2
        exit 1; }
}

if [[ "$NOTARIZE" == 1 ]]; then
    # Before the long build, not after it: is the Apple login there and working?
    xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 || {
        echo "FATAL: notarytool cannot sign in with the keychain profile \"$NOTARY_PROFILE\"." >&2
        echo "       Make it once (RELEASING.md, \"Once per Mac\"), and check the network." >&2
        exit 1; }
fi

TEST_APP=0 ./build_app.sh

echo "==> checking the signature"
codesign --verify --strict --deep "$APP"
DR=$(codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => //p')
case "$DR" in
    *"identifier \"$BUNDLE_ID\""*"certificate leaf"*) ;;
    *) echo "FATAL: the designated requirement names no certificate: $DR" >&2
       echo "       (an ad-hoc build cannot be installed by the in-app updater)" >&2; exit 1 ;;
esac
echo "    $DR"
if [[ "$NOTARIZE" == 1 ]]; then
    # Read into a variable first: under pipefail, "codesign | grep -q" fails when grep
    # leaves early and codesign is cut off mid-write.
    SIGNED=$(codesign -dvv "$APP" 2>&1)
    [[ "$SIGNED" == *"flags="*"runtime"* ]] \
        || { echo "FATAL: a Developer ID build must use the hardened runtime" >&2; exit 1; }
fi

if [[ "$NOTARIZE" == 1 ]]; then
    # The app first, so the copy inside the disk image and the copy in the zip both
    # carry Apple's ticket. Stapling adds a file the signature does not cover: the
    # signature stays valid.
    echo "==> notarising the app (Apple usually answers within a few minutes)"
    ditto -c -k --sequesterRsrc --keepParent "$APP" "$CHECK/submit.zip"
    notarize "$CHECK/submit.zip"
    rm -f "$CHECK/submit.zip"
    xcrun stapler staple -q "$APP"
    codesign --verify --strict --deep "$APP"
fi

SKIP_BUILD=1 ./make_installer.sh

if [[ "$NOTARIZE" == 1 ]]; then
    echo "==> signing and notarising the disk image"
    codesign --force --timestamp -s "$CODESIGN_IDENTITY" "$DMG"
    notarize "$DMG"
    xcrun stapler staple -q "$DMG"

    # Gatekeeper's own verdict on what people will download.
    echo "==> asking Gatekeeper"
    spctl --assess --type execute -vv "$APP" 2>&1 | sed 's/^/    /'
    spctl --assess --type open --context context:primary-signature -vv "$DMG" 2>&1 | sed 's/^/    /'
    spctl --assess --type execute "$APP"
    spctl --assess --type open --context context:primary-signature "$DMG"
    xcrun stapler validate -q "$APP"
    xcrun stapler validate -q "$DMG"
fi

echo "==> zipping the app for the in-app installer"
rm -f "$ZIP"
# ditto keeps the bundle's symlinks, permissions and signature; --keepParent puts
# ${APP_NAME}.app at the top of the archive, which is what the installer expects.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

# Unpack it the way the installer will and check it again: what a friend's copy
# accepts is what is in the zip, not what is in build/.
mkdir "$CHECK/unzipped"
ditto -x -k "$ZIP" "$CHECK/unzipped"
[[ "$(ls "$CHECK/unzipped")" == "${APP_NAME}.app" ]] || { echo "FATAL: the zip must hold ${APP_NAME}.app alone" >&2; exit 1; }
codesign --verify --strict --deep -R="$DR" "$CHECK/unzipped/${APP_NAME}.app"
if [[ "$NOTARIZE" == 1 ]]; then xcrun stapler validate -q "$CHECK/unzipped/${APP_NAME}.app"; fi
GOT=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$CHECK/unzipped/${APP_NAME}.app/Contents/Info.plist")
[[ "$GOT" == "$VERSION" ]] || { echo "FATAL: zip holds version $GOT, AppInfo says $VERSION" >&2; exit 1; }

echo "==> ready to publish version $VERSION"
echo "    $DMG  $(shasum -a 256 "$DMG" | cut -d' ' -f1)"
echo "    $ZIP  $(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
echo
echo "Nothing has been published. When you are ready (see RELEASING.md):"
echo "    git tag v$VERSION && git push origin v$VERSION"
echo "    gh release create v$VERSION $DMG $ZIP --title \"$APP_NAME $VERSION\" --notes-file <notes.md>"
