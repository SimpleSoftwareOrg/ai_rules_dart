#!/usr/bin/env bash
# D13 (for #829): coverage with the VM's legacy service. Branch v-covlegacy adds --disable-experimental-vm-service to the
# coverage VM flags. main against it at 20 and 60 libraries: LCOV byte for byte, coverage time (rotating rounds); then the
# variant with dart_runtime_service_vm.dart.snapshot moved out of the real SDK directory (as under remote execution).
set -euo pipefail
export SECTION_LIMIT=700 SMOKE_LIMIT=900
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; N="$HEAD/.optlab/abn.py"
ws() { # NAME REPO LIBS
  gen "$T/$1" "$2" --libraries=$3 --lines=$(( $3 * 250 )) --package-test > "$OUT/logs/gen-$1.log" 2>&1 || { tail -50 "$OUT/logs/gen-$1.log"; return 1; }
  cd "$T/$1"; bz build //tests:t0_test
}
first() {
  git -C "$HEAD" worktree add --detach "$T/r-leg" origin/optlab/L3/v-covlegacy > /dev/null
  ws m20 "$BASE" 20; ws l20 "$T/r-leg" 20
  local ob; ob=$(cd "$T/m20" && bazel info output_base 2>/dev/null)
  dirname "$(realpath "$(ls "$ob"/external/*/bin/dartvm | head -1)")" > "$T/sdkbin"
}
S() { local b; b=$(cat "$T/sdkbin")/snapshots; echo "mv -f $b/dart_runtime_service_vm.dart.snapshot $b/dart_runtime_service_vm.dart.snapshot.off 2>/dev/null || true"; }
R() { local b; b=$(cat "$T/sdkbin")/snapshots; echo "mv -f $b/dart_runtime_service_vm.dart.snapshot.off $b/dart_runtime_service_vm.dart.snapshot 2>/dev/null || true"; }
cov() { # WS TAG
  (cd "$T/$1" && bazel coverage --nocache_test_results --instrumentation_filter=^// //tests:t0_test > "$OUT/logs/cov-$2.log" 2>&1) || { echo "coverage $2 FAILS: $(grep -h -m3 -i 'snapshot\|service\|failed' "$T/$1/bazel-testlogs/tests/t0_test/test.log" 2>/dev/null | head -3 | tr '\n' ' ')" | tee -a "$SUM"; return 0; }
  cp "$T/$1/bazel-testlogs/tests/t0_test/coverage.dat" "$T/$2.dat"; echo "coverage $2: passes, $(grep -c '^DA:' "$T/$2.dat") DA, $(grep -c '^FN:' "$T/$2.dat") FN, $(grep -c '^BRDA:' "$T/$2.dat") BRDA" | tee -a "$SUM"
}
pair() { # LIBS ROUNDS
  local n=$1; [ "$n" = 20 ] || { ws "m$n" "$BASE" "$n"; ws "l$n" "$T/r-leg" "$n"; }
  bash -c "$(R)"; cov "m$n" "main$n"; cov "l$n" "legacy$n"
  echo "$n libraries: LCOV main vs legacy service: $(cmp -s "$T/main$n.dat" "$T/legacy$n.dat" && echo identical || echo DIFFERS)" | tee -a "$SUM"
  cmp -s "$T/main$n.dat" "$T/legacy$n.dat" || diff "$T/main$n.dat" "$T/legacy$n.dat" | head -10
  bash -c "$(S)"; cov "m$n" "main${n}_nosnap"; cov "l$n" "legacy${n}_nosnap"; bash -c "$(R)"
  [ -f "$T/legacy${n}_nosnap.dat" ] && echo "$n libraries: legacy without the snapshot vs main: $(cmp -s "$T/main$n.dat" "$T/legacy${n}_nosnap.dat" && echo identical || echo DIFFERS)" | tee -a "$SUM"
  local c="bazel coverage --nocache_test_results --instrumentation_filter=^// //tests:t0_test"
  python3 "$N" "coverage_legacy_service_$n" "$2" 1 "main=cd $T/m$n && $c" "legacy=cd $T/l$n && $c"
  (cd "$T/m$n"; bazel shutdown); (cd "$T/l$n"; bazel shutdown)
}
p20() { pair 20 10; }
p60() { pair 60 8; }
checks() { cd "$T/r-leg/rules_dart"; tests //dart/private/tools:test_runner_coverage_test //dart/tests:coverage_map_on_test //dart/tests:coverage_map_off_test; }
smoke first
section p20 p20
section p60 p60
section tests checks
finish
