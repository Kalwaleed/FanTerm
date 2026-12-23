#!/bin/bash
# Step 1: measure the old app, then run the hardware proof. Run in Terminal. Takes about 30 minutes.
set -euo pipefail
cd "$(dirname "$0")/.."
APP="Macs Fan Control"
PROBE=.build/release/fanterm-probe
mkdir -p logs
LOG="logs/step1-$(date +%Y%m%d-%H%M%S).log"

xcode-select -p >/dev/null 2>&1 || { echo "Install the Apple tools first: xcode-select --install"; exit 1; }
swift build -c release >/dev/null 2>&1 || { echo "Build failed. Run: swift build -c release"; exit 1; }
echo "The test needs administrator rights to write fan speeds."
sudo -v

windows() {
  osascript -l JavaScript -e 'ObjC.import("CoreGraphics");ObjC.import("Foundation");ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo(1,0))).filter(w=>/Fan Control/.test(w.kCGWindowOwnerName)&&w.kCGWindowLayer==0).map(w=>w.kCGWindowBounds.Width+"x"+w.kCGWindowBounds.Height).join(" ")' 2>/dev/null || true
}

if pid=$(pgrep -x "$APP"); then
  read -r -p "1. Open the $APP window with the full sensor list. Keep it visible. Then press Return. "
  echo "Measuring for 60 seconds. Do not close or cover the window."
  { echo "== 0. Old app, window $(windows)"
    sudo "$PROBE" cpu 60 "$pid" $(pgrep -f macsfancontrol.smcwrite | head -1) $(pgrep -x WindowServer)
    echo "window at end: $(windows)"; } | tee "$LOG"
  echo "2. Quit $APP now (toolbar icon > Quit). Waiting."
  while pgrep -x "$APP" >/dev/null; do sleep 1; done
else
  echo "$APP is not open, so its CPU use is not measured." | tee "$LOG"
fi

echo "3. The hardware test starts. Control-C stops it and returns the fans to Automatic."
echo "   After about 12 minutes it asks you to put the Mac to sleep one time."
# tee ignores Control-C, so that the last lines stay in the log.
# The exit code of the test, not of tee. It is kept, so that a caller can see a failed test.
code=0
sudo "$PROBE" proof | (trap '' INT; tee -a "$LOG") || code=${PIPESTATUS[0]}
echo "Done. Log: $PWD/$LOG"
echo "If the last line does not show 'automatic', run: sudo $PWD/$PROBE auto"
[ "$code" -eq 0 ] || echo "The test did not pass (exit code $code)."
exit "$code"
