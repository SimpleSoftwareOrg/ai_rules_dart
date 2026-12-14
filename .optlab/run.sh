#!/usr/bin/env bash
# C7: the life of one test by phase, outside Bazel: a package:test test above 600 libraries, the same above 20, and a plain dart_test; with the VM's own timeline.
set -euo pipefail
export SECTION_LIMIT=600 SMOKE_LIMIT=700
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; DC="--disk_cache=$T/dc"
mk() { local n=$1; shift; gen "$T/$n" "$HEAD" "$@" > "$OUT/logs/gen-$n.log" 2>&1 || { tail -50 "$OUT/logs/gen-$n.log"; return 1; }
  cd "$T/$n"; bz build "$DC" //tests:all; bz run "$DC" --script_path="$T/$n.sh" //tests:t0_test; cd "$GITHUB_WORKSPACE"; }
build() { sudo apt-get install -y -qq strace > "$OUT/logs/apt.log" 2>&1 || true; mk plain --libraries=20 --lines=5000; mk p20 --libraries=20 --lines=5000 --package-test; python3 "$HEAD/.optlab/life.py" 1 "p20=$T/p20:$T/p20.sh" "plain=$T/plain:$T/plain.sh"; mk p600 --libraries=600 --lines=150000 --package-test; }
life() { python3 "$HEAD/.optlab/life.py" 20 "p600=$T/p600:$T/p600.sh" "p20=$T/p20:$T/p20.sh" "plain=$T/plain:$T/plain.sh"; }
smoke build
section life life
finish
