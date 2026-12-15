#!/usr/bin/env bash
# D11: the vm-service isolate group (1,025 JIT compilations per test VM, d10): does it go without the SDK's
# dart_runtime_service_vm snapshot, or with --disable-experimental-vm-service, and what do wall and CPU do?
#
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
