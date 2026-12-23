#!/bin/sh
# Rebuild Recorder and relaunch it. Works from any folder.
#   scripts/rebuild.sh          build, quit the running app, open the new build
#   scripts/rebuild.sh test     run the unit tests first, stop if they fail
#   scripts/rebuild.sh test-only   run the unit tests, nothing else
#   scripts/rebuild.sh build    build only, don't launch (extra args go to xcodebuild)
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP="$ROOT/build/Build/Products/Debug/Recorder.app"
MODE=$1; [ $# -gt 0 ] && shift

# Sign with the stable "Recorder Dev" identity (scripts/make-dev-cert.sh) so macOS
# keeps granted permissions across rebuilds and worktrees. Local.xcconfig wins.
# No Team ID, so library validation rejects Xcode's debug dylib: build without it.
if [ ! -f "$ROOT/app/Config/Local.xcconfig" ]; then
  if security find-identity -p codesigning | grep -q '"Recorder Dev"'; then
    set -- CODE_SIGN_IDENTITY="Recorder Dev" ENABLE_DEBUG_DYLIB=NO "$@"
  else
    echo "warning: signing ad hoc, permissions reset every rebuild. Run scripts/make-dev-cert.sh once." >&2
  fi
fi

cd "$ROOT/app"
xcodegen --quiet
if [ "$MODE" = "test" ] || [ "$MODE" = "test-only" ]; then
  # Hardened runtime off for tests: a self-signed cert has no Team ID, so the test bundle would not load.
  xcodebuild test -project Recorder.xcodeproj -scheme Recorder -destination 'platform=macOS' -derivedDataPath "$ROOT/build" -quiet ENABLE_HARDENED_RUNTIME=NO "$@"
fi
[ "$MODE" = "test-only" ] && exit 0
xcodebuild build -project Recorder.xcodeproj -scheme Recorder -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$ROOT/build" -quiet "$@"
[ "$MODE" = "build" ] && exit 0

pkill -x Recorder 2>/dev/null && sleep 1 || true
open "$APP"
echo "Running $APP"
