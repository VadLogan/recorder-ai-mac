#!/bin/sh
# Rebuild Recorder and relaunch it. Works from any folder.
#   scripts/rebuild.sh          build, quit the running app, open the new build
#   scripts/rebuild.sh test     run the unit tests first, stop if they fail
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP="$ROOT/build/Build/Products/Debug/Recorder.app"

cd "$ROOT/app"
xcodegen --quiet
if [ "$1" = "test" ]; then
  # Hardened runtime off for tests: a self-signed cert has no Team ID, so the test bundle would not load.
  xcodebuild test -project Recorder.xcodeproj -scheme Recorder -destination 'platform=macOS' -derivedDataPath "$ROOT/build" -quiet  ENABLE_HARDENED_RUNTIME=NO
fi
xcodebuild build -project Recorder.xcodeproj -scheme Recorder -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$ROOT/build" -quiet

pkill -x Recorder 2>/dev/null && sleep 1 || true
open "$APP"
echo "Running $APP"
