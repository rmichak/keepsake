#!/bin/bash
# Regression check: opening a video in the viewer must not crash the app.
#
# Builds a throwaway library holding one generated video, points the given Keepsake.app at
# it, opens the video through the real window, and reports whether the app survived.
# The app's normal library setting is put back afterwards, whatever happens.
#
#   scripts/test-video-open.sh <path to Keepsake.app>
#   SHOT=/tmp/video.png scripts/test-video-open.sh <path to Keepsake.app>   also saves a picture of the window
#
# Needs ffmpeg, a built keepsake-cli (swift build -c release), and Accessibility permission
# for the terminal (the window is driven by scripts/ui.applescript).
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:?usage: test-video-open.sh <Keepsake.app>}"
WORK="$(mktemp -d)"
LIB="$WORK/Library"
SRC="$WORK/Source"
SAVED="$(defaults read com.michak.Keepsake libraryPath 2>/dev/null || true)"

restore() {
  pkill -x Keepsake 2>/dev/null
  if [ -n "$SAVED" ]; then defaults write com.michak.Keepsake libraryPath "$SAVED"; else defaults delete com.michak.Keepsake libraryPath 2>/dev/null; fi
  chmod -R u+w "$WORK" 2>/dev/null
  rm -rf "$WORK"
}
trap restore EXIT

mkdir -p "$SRC"
ffmpeg -loglevel error -f lavfi -i testsrc=duration=3:size=640x360:rate=24 -pix_fmt yuv420p "$SRC/2020-06-01 12.00.00.mp4" || { echo "RESULT: could not generate a test video"; exit 2; }
"$ROOT/.build/release/keepsake-cli" --library "$LIB" add "$SRC" >/dev/null || exit 2
"$ROOT/.build/release/keepsake-cli" --library "$LIB" run >/dev/null 2>&1
VIDEOS=$(sqlite3 "$LIB/Database/keepsake.sqlite" "select count(*) from asset where mediaType = 'video' and analysisVersion > 0")
[ "$VIDEOS" = "1" ] || { echo "RESULT: the test video was not imported"; exit 2; }

CRASHES_BEFORE=$(ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -c '^Keepsake')
pkill -x Keepsake 2>/dev/null
defaults write com.michak.Keepsake libraryPath "$LIB"
open "$APP"
for _ in 1 2 3 4 5 6 7 8 9 10; do
  [ "$(osascript "$ROOT/scripts/ui.applescript" count photo 2>/dev/null)" = "1" ] && break
  perl -e 'select(undef, undef, undef, 1.0)'
done
osascript "$ROOT/scripts/ui.applescript" press photo 1 >/dev/null 2>&1    # opens the video in the viewer
perl -e 'select(undef, undef, undef, 6.0)'

if pgrep -x Keepsake >/dev/null; then
  # Alive: make sure it really is showing the viewer, not still the grid.
  if [ "$(osascript "$ROOT/scripts/ui.applescript" count viewer.back 2>/dev/null)" = "1" ]; then
    # Optional: SHOT=<file.png> saves a picture of the window with the video showing.
    if [ -n "${SHOT:-}" ]; then
      WINDOW=$(swift "$ROOT/scripts/winid.swift" 2>/dev/null | head -1)
      [ -n "$WINDOW" ] && screencapture -x -o -l "$WINDOW" "$SHOT" && sips -Z 1200 "$SHOT" >/dev/null 2>&1
    fi
    echo "RESULT: PASS — the video opened in the viewer and the app is still running"
    STATUS=0
  else
    echo "RESULT: inconclusive — the app is running but the viewer did not open"
    STATUS=2
  fi
else
  perl -e 'select(undef, undef, undef, 4.0)'
  CRASHES_AFTER=$(ls "$HOME/Library/Logs/DiagnosticReports" 2>/dev/null | grep -c '^Keepsake')
  echo "RESULT: FAIL — the app quit when the video was opened (crash reports: $CRASHES_BEFORE before, $CRASHES_AFTER after)"
  STATUS=1
fi
exit $STATUS
