#!/usr/bin/env bash
# Builds the drag-to-Applications installer: build/QuickScribe.dmg
set -euo pipefail
cd "$(dirname "$0")"

# make_release.sh builds the app itself, has Apple notarise it, and only then asks for
# the disk image: SKIP_BUILD=1 packs the app already in build/ instead of rebuilding it.
if [[ "${SKIP_BUILD:-0}" == 1 ]]; then
    echo "==> packing the app already in build/"
else
    TEST_APP="${TEST_APP:-0}" ./build_app.sh   # an installer always carries the real app
fi

APP_NAME=$(sed -n 's/.*static let displayName = "\(.*\)"/\1/p' Sources/QuickScribe/AppInfo.swift)
SIGN_NOTE=$(codesign -dvv "build/${APP_NAME}.app" 2>&1 | sed -n 's/^Authority=//p' | head -1)
echo "==> installer will carry: ${SIGN_NOTE:-an ad-hoc signature}"
DMG="build/${APP_NAME// /-}.dmg"

# What the Read Me says about the first open and about updates depends on the
# signature: a Developer ID build that Apple has notarised opens like any other
# download, and anything else is blocked once.
case "$SIGN_NOTE" in
    "Developer ID Application"*)
        FIRST_OPEN="2. Open it from Applications. macOS asks once whether to open an app downloaded from the
   internet: click Open."
        SIGNATURE_LINE="Releases are signed with one Apple Developer ID," ;;
    *)
        FIRST_OPEN="2. Open it from Applications. macOS will block it the first time: this app is free and
   open source, and it is not signed with a paid Apple Developer ID, so macOS cannot
   check who made it. That block is macOS doing its job. Then open System Settings:
   \"Open Anyway\" appears there only after a launch attempt has actually been blocked, and
   it stays available for about an hour after the attempt. Click it where it appears next
   to the message about ${APP_NAME}. If you cannot see it where you are, search
   \"Open Anyway\" in System Settings. It is a one-time step."
        SIGNATURE_LINE="Releases share one steady self-made signature," ;;
esac

STAGE=$(mktemp -d)
trap 'rm -rf "${STAGE:?}"' EXIT

cp -R "build/${APP_NAME}.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/Read Me.txt" <<README
Installing ${APP_NAME}

What it needs, before you start:
- An Apple Silicon Mac running macOS 27
- Apple Intelligence turned on, for the AI cleanup. Dictation still works without it,
  with only the basic tidy-up.

1. Drag ${APP_NAME} to Applications.
${FIRST_OPEN}
3. Follow the setup window. It asks for the microphone, then opens the right page in
   System Settings > Privacy & Security. There, allow ${APP_NAME} under System & App
   Protection Override (macOS 27.3 and later) or Device Control and Data Access (27.0 to
   27.2). Allow Input Monitoring too if asked. It does not need Full Disk Access. Open
   setup again any time with Check Setup in the menu.
    If the menu bar says hotkeys are off but ${APP_NAME} already looks switched on there,
    remove it with the minus button and add it again.
4. Look for the icon in the menu bar. After setup there is no window. Hold
   control-command to talk, release to insert. The menu has Mode, Speech Model and Clean Up Model submenus, each
   naming the choice in use.

Updating:
The app asks GitHub at launch and once a day. When a newer version is out you get one
short notice on screen and the menu grows an "Install version X and Relaunch" item, with
"What's New in version X" beside it. One click downloads the new version, checks it is
signed by the same certificate as the app you are running, replaces the app and reopens
it. Nothing downloads until you click. If anything goes wrong the app is left as it was
and the release page opens: then quit the app, download the new disk image, drag the app
to Applications to replace the old one, and reopen. Coming from version 1.0, the old app is named QuickScribe Native,
not ${APP_NAME}: after installing this version, quit QuickScribe Native and drag it to
the Trash, or you will have both apps. ${SIGNATURE_LINE}
so an update is the same app to macOS. macOS may still ask for permissions after an update:
switch them back on if the hotkeys stop working. If a switch already looks on but the
hotkeys are dead, remove ${APP_NAME} from that list with the minus button and add it
again. Coming from version 1.0, which had a throwaway signature, expect to
grant permissions once more whatever you do. If you saved an API key, macOS may ask
for your password after an update so ${APP_NAME} can read it: choose Always Allow.

Your words stay on this Mac unless you set an address in Settings > Inference server.
With an address, the routes you switch in the menu bar (speech, cleanup, or both) go to
that address, plus your API key when the service asks for one. Press Test Connection
there to see how many speech and clean up models it has; choose them from the Speech
Model and Clean Up Model submenus, where Apple Native is always first. With no address,
only Apple Native is offered, and nothing leaves the Mac except the version check at
launch and once a day, which sends only the app name and version; like any web request,
it lets GitHub see your network address. Choosing Install also downloads the update
from GitHub.
README

rm -f "$DMG"
hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$STAGE" -format ULFO "$DMG"
hdiutil verify -quiet "$DMG"
echo "==> built: $DMG ($(du -h "$DMG" | cut -f1 | xargs))"
