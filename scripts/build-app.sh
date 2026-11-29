#!/bin/bash
# Build Keepsake.app. Usage: scripts/build-app.sh [Debug|Release]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-Release}"
cd "$ROOT/App" && xcodegen generate --quiet
cd "$ROOT"
xcodebuild -project App/Keepsake.xcodeproj -scheme Keepsake -configuration "$CONFIG" \
  -derivedDataPath build/DerivedData -destination 'platform=macOS,arch=arm64' build 2>&1 \
  | grep -E "error:|BUILD (SUCCEEDED|FAILED)" | grep -v -E "^\s*\||CoreSimulator|DVTPlugIn|macro expansion" | sed "s|$ROOT/||" | cut -c1-280 | sort -u
APP="$ROOT/build/DerivedData/Build/Products/$CONFIG/Keepsake.app"
# Video playback aborts at run time if AVKit is not linked (see App/project.yml). Catch that here.
if [ -x "$APP/Contents/MacOS/Keepsake" ] && ! otool -L "$APP/Contents/MacOS/Keepsake" | grep -q "AVKit.framework"; then
  echo "error: the built app does not link AVKit.framework; opening a video would crash it"
  exit 1
fi
echo "App: $APP"
