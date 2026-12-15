#!/usr/bin/env bash
# D12b (more rounds; the legacy service flag on the command line):
# D12: the VM service isolate every JIT VM starts (d11: -12.6 ms wall, -45 ms CPU per test VM without it). End to end,
# in one workspace: the snapshot `dart_runtime_service_vm.dart.snapshot` is moved out of the real SDK directory for one
# arm and back for the other (it is no Bazel input, so Bazel's options and caches stay the same). `bazel test` of the 20
# tests of a 20-library graph, one test alone, and a 60-library kernel binary started by `dart`. Then what coverage does
# without the snapshot, with and without --disable-experimental-vm-service (DART_VM_OPTIONS).
set -euo pipefail
export SECTION_LIMIT=700 SMOKE_LIMIT=900
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; N="$HEAD/.optlab/abn.py"
first() {
  gen "$T/pm" "$BASE" --libraries=20 --lines=5000 --package-test > "$OUT/logs/gen-pm.log" 2>&1 || { tail -50 "$OUT/logs/gen-pm.log"; return 1; }
  cd "$T/pm"; bz build //tests:all; bz test //tests:all
  local ob; ob=$(bazel info output_base 2>/dev/null)
  SDKBIN=$(dirname "$(realpath "$(ls "$ob"/external/*/bin/dartvm | head -1)")"); echo "$SDKBIN" > "$T/sdkbin"
  ls -la "$SDKBIN/snapshots/" | grep -i service | tee -a "$SUM"
  gen "$T/b60" "$BASE" --libraries=60 --lines=15000 --binary > "$OUT/logs/gen-b60.log" 2>&1 || { tail -50 "$OUT/logs/gen-b60.log"; return 1; }
  cd "$T/b60"; bz build //bin:kernel
  echo "$(bazel info execution_root 2>/dev/null)/$(bazel cquery //bin:kernel --output=files 2>/dev/null | grep '\.dill$' | head -1)" > "$T/dill"
}
S() { local b; b=$(cat "$T/sdkbin")/snapshots; echo "mv -f $b/dart_runtime_service_vm.dart.snapshot $b/dart_runtime_service_vm.dart.snapshot.off 2>/dev/null || true"; }
R() { local b; b=$(cat "$T/sdkbin")/snapshots; echo "mv -f $b/dart_runtime_service_vm.dart.snapshot.off $b/dart_runtime_service_vm.dart.snapshot 2>/dev/null || true"; }
endtoend() {
  local c="cd $T/pm && bazel test --nocache_test_results"
  python3 "$N" test_20_of_20_service 16 2 "service=$(R) && $c //tests:all" "no_service=$(S) && $c //tests:all"
  python3 "$N" test_1_service 16 2 "service=$(R) && $c //tests:t0_test" "no_service=$(S) && $c //tests:t0_test"
  local dart; dart="$(cat "$T/sdkbin")/dart"
  python3 "$N" kernel_binary_60_service 20 2 "service=$(R) && $dart $(cat "$T/dill") > /dev/null" "no_service=$(S) && $dart $(cat "$T/dill") > /dev/null" "legacy_flag=$(R) && $dart --disable-experimental-vm-service $(cat "$T/dill") > /dev/null"
  bash -c "$(R)"
}
flags() { # outside Bazel: what a VM asked for a service does without the snapshot
  local dart dill; dart="$(cat "$T/sdkbin")/dart"; dill=$(cat "$T/dill")
  bash -c "$(S)"
  for f in "--enable-vm-service=0" "--disable-experimental-vm-service --enable-vm-service=0" "--observe=0"; do
    if out=$(timeout 20 "$dart" $f "$dill" 2>&1); then echo "no snapshot, dart $f: exit 0, prints $(echo "$out" | tail -1)" | tee -a "$SUM"; else echo "no snapshot, dart $f: exit $?: $(echo "$out" | head -3 | tr '\n' ' ')" | tee -a "$SUM"; fi
  done
  if out=$(DART_VM_OPTIONS=--disable-experimental-vm-service timeout 20 "$dart" --enable-vm-service=0 "$dill" 2>&1); then echo "no snapshot, DART_VM_OPTIONS legacy + --enable-vm-service=0: exit 0" | tee -a "$SUM"; else echo "no snapshot, DART_VM_OPTIONS legacy: exit $?: $(echo "$out" | head -2 | tr '\n' ' ')" | tee -a "$SUM"; fi
  bash -c "$(R)"
}
smoke first
section endtoend endtoend
section flags flags
finish
