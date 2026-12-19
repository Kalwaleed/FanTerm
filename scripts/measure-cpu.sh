#!/bin/bash
# Exact CPU use of a fan app. WindowServer comes from ps (0.01 s steps). No administrator rights.
#   scripts/measure-cpu.sh fanterm|old <seconds>
# The FanTerm helper is a root program, so it reports its own CPU time in the macOS log.
set -euo pipefail
cd "$(dirname "$0")/.."
seconds="${2:-60}"
case "${1:-}" in
  fanterm) app="FanTerm" ;;
  old) app="Macs Fan Control" ;;
  *) echo "measure-cpu.sh fanterm|old <seconds>"; exit 2 ;;
esac
pid=$(pgrep -x "$app") || { echo "$app does not run."; exit 1; }
ws=$(pgrep -x WindowServer)
echo "WindowServer before: $(ps -o time= -p "$ws")"
.build/release/fanterm-probe cpu "$seconds" "$pid"
echo "WindowServer after:  $(ps -o time= -p "$ws")"
if [ "$app" = FanTerm ]; then
  /usr/bin/log show --last "$((seconds / 60 + 12))m" --style compact --predicate 'subsystem == "io.github.kalwaleed.fanterm.helper"' | grep "helper CPU" | tail -3 || true
fi
