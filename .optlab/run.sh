#!/usr/bin/env bash
# D14 (for #829, daytime slot): the VM of one package:test test with and without the SDK's VM service snapshot, 30
# paired runs (wall and CPU, sign test); then `bazel test` of 20 tests, 24 rotating rounds, the snapshot moved out of
# the real SDK directory for one arm.
set -euo pipefail
export SECTION_LIMIT=500 SMOKE_LIMIT=600
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; N="$HEAD/.optlab/abn.py"
first() {
  gen "$T/pm" "$BASE" --libraries=20 --lines=5000 --package-test > "$OUT/logs/gen-pm.log" 2>&1 || { tail -50 "$OUT/logs/gen-pm.log"; return 1; }
  cd "$T/pm"; bz build //tests:all; bz run --script_path="$T/pm.sh" //tests:t0_test
  local ob; ob=$(bazel info output_base 2>/dev/null)
  dirname "$(realpath "$(ls "$ob"/external/*/bin/dartvm | head -1)")" > "$T/sdkbin"
}
S() { local b; b=$(cat "$T/sdkbin")/snapshots; echo "mv -f $b/dart_runtime_service_vm.dart.snapshot $b/dart_runtime_service_vm.dart.snapshot.off 2>/dev/null || true"; }
R() { local b; b=$(cat "$T/sdkbin")/snapshots; echo "mv -f $b/dart_runtime_service_vm.dart.snapshot.off $b/dart_runtime_service_vm.dart.snapshot 2>/dev/null || true"; }
vm() { PAIRS=30 python3 "$HEAD/.optlab/runnerjit.py" 3 "main=$T/pm:$T/pm.sh"; }
suite() {
  local c="cd $T/pm && bazel test --nocache_test_results //tests:all"
  python3 "$N" test_20_of_20_service 24 2 "service=$(R) && $c" "no_service=$(S) && $c"
  bash -c "$(R)"
}
smoke first
section vm vm
section suite suite
finish
