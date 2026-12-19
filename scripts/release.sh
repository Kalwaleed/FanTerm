#!/bin/bash
# Builds dist/FanTerm-<version>.dmg: signed, notarized and ready to download. No administrator rights.
# It needs a "Developer ID Application" certificate, and one time:
#   xcrun notarytool store-credentials fanterm --apple-id <email> --team-id <team>
# The password stays in the keychain. Do not put it in a file or on a command line.
set -euo pipefail
cd "$(dirname "$0")/.."
PROFILE="${FANTERM_PROFILE:-fanterm}"
IDENTITY="${FANTERM_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: .*\)"/\1/p' | head -1)}"
[ -n "$IDENTITY" ] || { echo "No Developer ID Application certificate."; exit 1; }
HELPER_ID=io.github.kalwaleed.fanterm.helper
VERSION=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)

# The work folder is not in Documents, because macOS adds attributes there that stop the signature.
OUT=$(mktemp -d)
VOLUME=""
finish() { [ -z "$VOLUME" ] || hdiutil detach -quiet -force "$VOLUME" || true; rm -rf "$OUT"; }
trap finish EXIT

notarize() { # file
  xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --timeout 30m | tee "$OUT/notary.log"
  grep -q "status: Accepted" "$OUT/notary.log" || { echo "Apple did not accept $1. Run: xcrun notarytool log <id> --keychain-profile $PROFILE"; exit 1; }
}

echo "== Test and build"
swift test > "$OUT/test.log" 2>&1 || { grep -E "error:|✘" "$OUT/test.log"; echo "The tests failed."; exit 1; }
# No folder names of this Mac in the program.
swift build -c release -Xswiftc -file-prefix-map -Xswiftc "$PWD=." > "$OUT/build.log" 2>&1 || { grep "error:" "$OUT/build.log"; echo "The build failed."; exit 1; }
BIN=$(swift build -c release --show-bin-path 2>/dev/null)
APP="$OUT/FanTerm.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Library/LaunchDaemons"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/FanTerm.icns LICENSE "$APP/Contents/Resources/"
cp "Resources/$HELPER_ID.plist" "$APP/Contents/Library/LaunchDaemons/"
cp "$BIN/FanTerm" "$BIN/fanterm-helper" "$BIN/fanterm-probe" "$APP/Contents/MacOS/"
strip -S -x "$APP/Contents/MacOS/"* 2>/dev/null
if strings -a "$APP/Contents/MacOS/"* | grep -F "$HOME"; then echo "The program contains a folder name of this Mac."; exit 1; fi
xattr -cr "$APP"

echo "== Sign: $IDENTITY"
codesign --force --options runtime --timestamp --identifier "$HELPER_ID" --sign "$IDENTITY" "$APP/Contents/MacOS/fanterm-helper"
codesign --force --options runtime --timestamp --identifier io.github.kalwaleed.fanterm.probe --sign "$IDENTITY" "$APP/Contents/MacOS/fanterm-probe"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --strict --deep "$APP"

echo "== Notarize the app"
ditto -c -k --keepParent "$APP" "$OUT/app.zip"
notarize "$OUT/app.zip"
xcrun stapler staple -q "$APP"

echo "== Disk image"
[ ! -e /Volumes/FanTerm ] || { echo "Eject the FanTerm disk first."; exit 1; }
mkdir "$OUT/disk"
ditto "$APP" "$OUT/disk/FanTerm.app"
ln -s /Applications "$OUT/disk/Applications"
hdiutil create -quiet -volname FanTerm -srcfolder "$OUT/disk" -fs HFS+ -format UDRW "$OUT/write.dmg"
hdiutil attach -quiet -noautoopen "$OUT/write.dmg"; VOLUME=/Volumes/FanTerm
osascript >/dev/null <<'S' || echo "Finder did not set the window layout. The disk image still works."
with timeout of 60 seconds
tell application "Finder"
  tell disk "FanTerm"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {300, 200, 840, 540}
    set options to the icon view options of container window
    set arrangement of options to not arranged
    set icon size of options to 112
    set text size of options to 13
    set position of item "FanTerm.app" of container window to {140, 150}
    set position of item "Applications" of container window to {400, 150}
    update without registering applications
    delay 1
    close
  end tell
end tell
end timeout
S
rm -rf "$VOLUME/.fseventsd" "$VOLUME/.Trashes"
sync; hdiutil detach -quiet "$VOLUME"; VOLUME=""
mkdir -p dist
DMG="dist/FanTerm-$VERSION.dmg"
rm -f "$DMG"
hdiutil convert -quiet "$OUT/write.dmg" -format UDZO -o "$OUT/final.dmg"
codesign --force --timestamp --sign "$IDENTITY" "$OUT/final.dmg"

echo "== Notarize the disk image"
notarize "$OUT/final.dmg"
xcrun stapler staple -q "$OUT/final.dmg"
spctl -a -t open --context context:primary-signature "$OUT/final.dmg"
cp "$OUT/final.dmg" "$DMG"
echo "Ready: $DMG"
shasum -a 256 "$DMG"
