#!/bin/sh
# B-014 regression check: rebuilds must keep the same code identity, or macOS
# drops Screen Recording, Microphone and the other permissions on every build.
# Builds twice and checks the designated requirement is identical and not the
# cdhash: an ad hoc requirement is the cdhash, which changes with any code change.
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP="$ROOT/build/Build/Products/Debug/Recorder.app"
dr() { "$ROOT/scripts/rebuild.sh" build >/dev/null; codesign -d -r- "$APP" 2>&1 | grep designated; }
A=$(dr); B=$(dr)
echo "build 1: $A"; echo "build 2: $B"
case "$A" in *cdhash*) echo "FAIL: ad hoc signature, identity changes with every build"; exit 1;; esac
[ "$A" = "$B" ] || { echo "FAIL: identity changed between builds"; exit 1; }
echo "OK: stable signing identity"
