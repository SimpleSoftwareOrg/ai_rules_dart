#!/usr/bin/env bash
# D10: a package:test test's VM has three isolate groups that JIT-compile (d8: 257 runner, 1,386 and 1,025 more). Which
# are they? The timeline's events per group; then the same VM from an SDK copy without kernel-service.dart.snapshot:
# does a group disappear, and what do wall and CPU do (10 rotating rounds of 2 runs)?
set -euo pipefail
export SECTION_LIMIT=600 SMOKE_LIMIT=900
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"
first() {
  gen "$T/pm" "$BASE" --libraries=20 --lines=5000 --package-test > "$OUT/logs/gen-pm.log" 2>&1 || { tail -50 "$OUT/logs/gen-pm.log"; return 1; }
  cd "$T/pm"; bz build //tests:all; bz run --script_path="$T/pm.sh" //tests:t0_test
}
vm() { python3 "$HEAD/.optlab/runnerjit.py" 10 "main=$T/pm:$T/pm.sh"; }
smoke first
section vm vm
finish
