#!/bin/bash
# Test helper: relaunch the Debug app on a screen and capture its window.  shot.sh <startScreen> <out.png> [wait seconds]
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/DerivedData/Build/Products/Debug/Keepsake.app"
pkill -x Keepsake 2>/dev/null; perl -e 'select(undef,undef,undef,0.8)'
open -g "$APP" --args -startScreen "$1"
perl -e "select(undef,undef,undef,${3:-5})"
# The main window is the largest; a sheet (4th argument "sheet") is the next one down.
if [ "${4:-}" = "sheet" ]; then ID=$(swift "$ROOT/scripts/winid.swift" 2>/dev/null | sed -n 2p); else ID=$(swift "$ROOT/scripts/winid.swift" 2>/dev/null | head -1); fi
[ -z "$ID" ] && { echo "no window"; exit 1; }
screencapture -x -o -l "$ID" "$2" && sips -Z 1400 "$2" >/dev/null 2>&1 && echo "captured $2"
