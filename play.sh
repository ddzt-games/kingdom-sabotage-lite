#!/usr/bin/env bash
# Launch Kingdom Sabotage Lite.
#   ./play.sh          one window
#   ./play.sh 2        two windows, for testing host + join on one machine
set -uo pipefail
cd "$(dirname "$0")"

find_godot() {
  [ -n "${GODOT:-}" ] && { echo "$GODOT"; return; }
  for c in /Applications/Godot.app/Contents/MacOS/Godot \
           "$HOME/Applications/Godot.app/Contents/MacOS/Godot" \
           /Applications/Godot_mono.app/Contents/MacOS/Godot; do
    [ -x "$c" ] && { echo "$c"; return; }
  done
  command -v godot 2>/dev/null && return
  command -v godot4 2>/dev/null && return
}

GODOT_BIN="$(find_godot)"
if [ -z "$GODOT_BIN" ]; then
  echo "Godot 4 not found. Install it from https://godotengine.org/download"
  echo "or point this script at it:  GODOT=/path/to/godot ./play.sh"
  exit 127
fi

n="${1:-1}"
for i in $(seq 1 "$n"); do
  "$GODOT_BIN" --path . &
  sleep 1
done
wait
