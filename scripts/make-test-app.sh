#!/bin/bash
# Makes a separately named copy of a built Keepsake.app for click-through testing.
#
# The copy is called KeepsakeTest, with its own bundle id (com.michak.KeepsakeTest), so it has
# its own settings and its own process name. A test can then run it on a throwaway library
# while the real Keepsake keeps running on the real one, untouched:
#
#   scripts/make-test-app.sh build/DerivedData/Build/Products/Release/Keepsake.app /some/scratch/dir
#   defaults write com.michak.KeepsakeTest libraryPath /some/scratch/dir/Library
#   open /some/scratch/dir/KeepsakeTest.app --args -startScreen folders
#   KEEPSAKE_PROCESS=KeepsakeTest osascript scripts/ui.applescript count photo
#   pkill -x KeepsakeTest; defaults delete com.michak.KeepsakeTest
set -euo pipefail
SRC="${1:?usage: make-test-app.sh <Keepsake.app> <destination folder>}"
DEST="${2:?usage: make-test-app.sh <Keepsake.app> <destination folder>}"
APP="$DEST/KeepsakeTest.app"
mkdir -p "$DEST"
[ -d "$APP" ] && rm -rf "$APP"
ditto "$SRC" "$APP"
mv "$APP/Contents/MacOS/Keepsake" "$APP/Contents/MacOS/KeepsakeTest"
PLIST="$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleExecutable KeepsakeTest" -c "Set :CFBundleName KeepsakeTest" -c "Set :CFBundleIdentifier com.michak.KeepsakeTest" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName KeepsakeTest" "$PLIST" 2>/dev/null || true
codesign --force --deep --sign - "$APP" >/dev/null 2>&1
echo "$APP"
