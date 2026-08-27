#!/usr/bin/env bash
# Launch Kingdom Sabotage Lite.
#   ./play.sh            one window
#   ./play.sh 2          two windows, for testing host + join on one machine
#   ./play.sh 1 metal    force the native Metal renderer (macOS)
#   ./play.sh 1 gl       force gl_compatibility, the project default
#
# Why the renderer switch exists: project.godot pins gl_compatibility, which on
# macOS is Apple's DEPRECATED OpenGL, running on top of Metal via a translation
# layer ("OpenGL API 4.1 Metal - Compatibility" in the startup banner). It is a
# known source of random multi-hundred-millisecond stalls. gl_compatibility is
# still the right default if a web export is ever wanted — it is the only
# renderer that targets WebGL — so this stays a launch flag rather than a
# project setting until we know which way the tradeoff should go.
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
renderer="${2:-}"

args=(--path .)
case "$renderer" in
  metal)  args+=(--rendering-method mobile --rendering-driver metal) ;;
  metal+) args+=(--rendering-method forward_plus --rendering-driver metal) ;;
  gl)     args+=(--rendering-method gl_compatibility --rendering-driver opengl3) ;;
  "")     ;;
  *) echo "Unknown renderer '$renderer' (use: metal, metal+, gl)"; exit 2 ;;
esac
[ -n "$renderer" ] && echo "renderer: $renderer"

for i in $(seq 1 "$n"); do
  "$GODOT_BIN" "${args[@]}" &
  sleep 1
done
wait
