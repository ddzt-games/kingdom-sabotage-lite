#!/usr/bin/env bash
# Headless verification suite. Set GODOT to your Godot 4 binary if it is not on PATH.
#   ./run_tests.sh
set -uo pipefail
cd "$(dirname "$0")"
if [ -z "${GODOT:-}" ]; then
  for c in /Applications/Godot.app/Contents/MacOS/Godot \
           "$HOME/Applications/Godot.app/Contents/MacOS/Godot" \
           "$(command -v godot 2>/dev/null)" "$(command -v godot4 2>/dev/null)"; do
    [ -n "$c" ] && [ -x "$c" ] && { GODOT="$c"; break; }
  done
fi
[ -n "${GODOT:-}" ] || { echo "Godot 4 not found. Set GODOT=/path/to/godot"; exit 127; }

fails=0
run() {  # run <label> <scene>
  echo "── $1"
  "$GODOT" --headless --path . "$2" 2>&1 | sed '/^Godot Engine v/d'
  local rc=${PIPESTATUS[0]}
  [ "$rc" -ne 0 ] && { echo "!! $1 FAILED (exit $rc)"; fails=$((fails+1)); }
  echo
}

run "full bot match + map/graph checks" res://tests/Sim.tscn
run "objective rules (poison timeout / wipe / rescue)" res://tests/PoisonCase.tscn

echo "── live two-peer networking"
"$GODOT" --headless --path . res://tests/NetHost.tscn > /tmp/ksl_host.log 2>&1 &
host_pid=$!
sleep 2
"$GODOT" --headless --path . res://tests/NetClient.tscn 2>&1 | sed '/^Godot Engine v/d'
client_rc=${PIPESTATUS[0]}
wait $host_pid; host_rc=$?
sed '/^Godot Engine v/d' /tmp/ksl_host.log
[ "$client_rc" -ne 0 ] && { echo "!! net client FAILED"; fails=$((fails+1)); }
[ "$host_rc" -ne 0 ] && { echo "!! net host FAILED"; fails=$((fails+1)); }
echo

if [ "$fails" -eq 0 ]; then echo "ALL SUITES PASSED"; else echo "$fails SUITE(S) FAILED"; exit 1; fi
