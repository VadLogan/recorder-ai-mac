#!/bin/sh
# 047: tries Make Secure on a real recording of a page of made-up secrets (secure-check.html).
#   scripts/secure-check.sh            opens this build with a library of its own, waits for your recording, then checks it
#   scripts/secure-check.sh <folder>   checks a copy of that recording, which stays as it is
# Your recordings folder is never opened. Quit Recorder yourself first: two at once would share the hotkeys.
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP="$ROOT/build/Build/Products/Debug/Recorder.app"
OUT="$ROOT/build/secure-check"
LIBRARY="$OUT/recordings"
mkdir -p "$LIBRARY"

ready() { ls -t "$LIBRARY"/*/manifest.json 2>/dev/null | while read -r m; do grep -q '"status" *: *"ready"' "$m" && dirname "$m" && break; done || true; }

if [ $# -gt 0 ]; then
  RECORDING=$(cd "$1" && pwd)
else
  if pgrep -x Recorder >/dev/null; then echo "Recorder is running. Quit it from its menu, then run this again."; exit 1; fi
  echo "Building..."
  "$ROOT/scripts/rebuild.sh" build
  BEFORE=$(ready)
  open -n --env RECORDER_RECORDINGS_DIR="$LIBRARY" "$APP"
  open "$ROOT/scripts/secure-check.html"
  cat <<'TEXT'

1. Make the browser window with the page full screen (Control-Command-F), zoom 100% (Command-0).
2. In Recorder, record the entire screen. Microphone off is fine.
3. Click the page once and press Space. It plays for about 75 seconds. Stop the recording when it says Done.

Waiting for the recording...
TEXT
  # Load: every process that records, a line per second and phase. After Stop the hidden folder has a manifest.
  : > "$OUT/load.txt"
  while :; do
    RECORDING=$(ready)
    [ -n "$RECORDING" ] && [ "$RECORDING" != "$BEFORE" ] && break
    pgrep -f "$APP/Contents/MacOS/Recorder" >/dev/null || { echo "Recorder was quit before a recording was finished."; exit 1; }
    PARTIAL=$(ls -d "$LIBRARY"/.*.partial 2>/dev/null | head -1)
    PHASE=before; [ -n "$PARTIAL" ] && PHASE=recording; [ -n "$PARTIAL" ] && [ -f "$PARTIAL/manifest.json" ] && PHASE=processing
    # The first sample of top is since each process began.
    top -l 2 -s 1 -stats cpu,command | awk -v phase=$PHASE '/^%CPU/ { n++ } n == 2 && $2 ~ /^(Recorder|WindowServer|replayd|VTEncoderXPCServ)/ { sum[$2] += $1 }
      END { for (p in sum) print phase, p, sum[p] }' >> "$OUT/load.txt"
  done
  pkill -f "$APP/Contents/MacOS/Recorder" || true # the one opened above
fi

echo "Checking a copy of $(basename "$RECORDING")..."
rm -rf "$OUT/hidden" "$OUT/report.md"
TEST_RUNNER_RECORDER_SECURE_PATH="$RECORDING" TEST_RUNNER_RECORDER_SECURE_REPORT="$OUT/report.md" TEST_RUNNER_RECORDER_SECURE_KEEP="$OUT/hidden" \
  "$ROOT/scripts/rebuild.sh" test-only -only-testing:RecorderTests/RealRecordingCheck/testReport
if [ $# -eq 0 ]; then
  { echo "Load, % of one core (mean, highest):"; echo
    awk '{ k = $1 " " $2; n[k]++; s[k] += $3; if ($3 > m[k]) m[k] = $3 } END { for (k in n) printf "- %s: %.0f, %.0f\n", k, s[k] / n[k], m[k] }' "$OUT/load.txt" | sort; } >> "$OUT/report.md"
fi
echo; cat "$OUT/report.md"; echo
echo "Report: $OUT/report.md"
echo "The hidden version, to look at: open \"$OUT/hidden/$(basename "$RECORDING")/video.mp4\""
