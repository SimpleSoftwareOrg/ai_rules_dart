#!/usr/bin/env bash
# flutter_tester started from an isolate snapshot that already holds the framework (the base kernel), instead of loading 23 MB of kernel per test.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY"; export D="$T/d" N="$T/snap" W="$T/ws"
. "$L/sections.sh"
check() {
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  python3 "$L/gen.py" "$W" "$HEAD" --packages 24 --files 5; mkdir -p "$D" "$N"; cp "$L/dump.sh" "$D/"
  cd "$W"; last 1 bazel build --nobuild //packages/...
}
build() {
  cd "$W"; last 3 bazel test //packages/...
  last 3 bazel test //packages/pkg23:a_test --nocache_test_results --spawn_strategy=local --run_under="$D/dump.sh"
  env -i PATH="$PATH" bash "$D/replay.sh" 2>&1 | tail -8
  grep -oE '"?FLUTTER_TEST_[A-Z_]*=.*' "$D/replay.sh" | cut -c1-200
  E="$(bazel info output_base 2> /dev/null)/external"; ls "$E" | grep flutter_ | head -30; find -L "$E"/ai_rules_flutter++flutter+flutter_* -maxdepth 8 -type f \( -name 'gen_snapshot*' -o -name 'flutter_tester*' -o -name 'platform_strong.dill' -o -name '*isolate_snapshot*' \) -printf '%s %p\n' 2> /dev/null | tee "$T/files" || true; grep -q 'platform_strong.dill' "$T/files"
  find -L bazel-bin/external -name '*flutter_base.dill' -printf '%s %p\n' | head -2 | tee "$T/base"
}
snapshot() {
  local gs pl base; R="$(sed -n "s/^cd '\(.*\)'$/\1/p" "$D/replay.sh")"
  grep -vE 'product|release' "$T/files" > "$T/f2"; mv "$T/f2" "$T/files"; cat "$T/files"; pl="$(grep -m1 'platform_strong.dill' "$T/files" | cut -d' ' -f2)"; base="$(readlink -f "$W/$(head -1 "$T/base" | cut -d' ' -f2)")"
  cat "$pl" "$base" > "$N/all.dill"; ls -l "$N/all.dill"
  local tester v; tester="$(grep 'flutter_tester$' "$T/files" | head -1 | cut -d' ' -f2)"
  # The wrapper stands for a runner that passes these five flags; with no base kernel named, the runner hands the test's own kernel over as it is.
  # The runner takes the tester from runfiles only: the wrappers go into the test's runfiles tree.
  # R is the test's _main; the runner maps the apparent name of the lab module (lab) to _main.
  mkdir -p "$R/lab"
  printf '#!/bin/sh\nexec %s --snapshot-asset-path=%s --vm-snapshot-data=data.bin --vm-snapshot-instr=text.bin --isolate-snapshot-data=data.bin --isolate-snapshot-instr=text.bin "$@"\n' "$tester" "$N" > "$R/lab/snap_tester"
  printf '#!/bin/sh\nexec %s "$@"\n' "$tester" > "$R/lab/plain_tester"; chmod +x "$R/lab/snap_tester" "$R/lab/plain_tester"; ls -l "$R/lab"
  sed -E "s#^(declare -x|export) FLUTTER_TEST_TESTER=.*#export FLUTTER_TEST_TESTER=lab/lab/plain_tester#" "$D/replay.sh" > "$D/a.sh"
  sed -E "s#^(declare -x|export) FLUTTER_TEST_TESTER=.*#export FLUTTER_TEST_TESTER=lab/lab/snap_tester#; /^(declare -x|export) FLUTTER_TEST_BASE_DILL=/d" "$D/replay.sh" > "$D/b.sh"
  diff "$D/a.sh" "$D/b.sh" || true
  echo "=== a"; env -i PATH="$PATH" bash "$D/a.sh" > "$T/a.out" 2>&1 || { tail -30 "$T/a.out"; return 1; }; tail -8 "$T/a.out"
  # Does the runner start without a base kernel? With the base dill named again, b runs the full kernel on the snapshot.
  sed -E "s#^(declare -x|export) FLUTTER_TEST_TESTER=.*#export FLUTTER_TEST_TESTER=lab/lab/snap_tester#" "$D/replay.sh" > "$D/b2.sh"
  rm -f "$N/gs"
  for gs in $(grep 'gen_snapshot$' "$T/files" | cut -d' ' -f2 | sort -r); do
    [ -x "$gs" ] || continue
    for v in "--enable_asserts" ""; do # shellcheck disable=SC2086
      rm -f "$N"/*.bin; echo "--- $gs $v"
      /usr/bin/time -f '%e s %M kB' "$gs" --snapshot_kind=core --enable_mirrors=false $v --snapshot_data="$N/data.bin" --snapshot_text="$N/text.bin" "$N/all.dill" 2>&1 | tail -12 || true
      [ -s "$N/data.bin" ] || continue
      ls -l "$N"; echo "=== b"
      if env -i PATH="$PATH" bash "$D/b.sh" > "$T/b.out" 2>&1; then tail -15 "$T/b.out"; echo "$gs" > "$N/gs"; break 2; fi
      tail -25 "$T/b.out" | cut -c1-400 || true
      echo "=== b2 (base kernel named as well)"; env -i PATH="$PATH" bash "$D/b2.sh" > "$T/b2.out" 2>&1 && echo "b2 passes" || true; tail -12 "$T/b2.out" | cut -c1-400 || true
    done
  done
  test -s "$N/gs"; echo "a test starts from a snapshot of the framework made by ${gs#*external/} $v" | tee -a "$S"
}
timing() {
  python3 "$AB" --name one_test_from_a_framework_snapshot --pairs 20 --warmup 2 --a "env -i PATH=$PATH bash $D/a.sh" --b "env -i PATH=$PATH bash $D/b.sh"
  for v in a b; do /usr/bin/time -f "$v: %e s, user %U, sys %S, %M kB" env -i PATH="$PATH" bash "$D/$v.sh" 2>&1 | tail -1 | tee -a "$S"; done
}
jit() { # an app-jit snapshot of the framework, compiled without a training run (--compile_all), on top of the core one
  local gs R; gs="$(cat "$N/gs")"; mkdir -p "$N/j"; R="$(sed -n "s/^cd '\(.*\)'$/\1/p" "$D/replay.sh")"
  "$gs" --help --verbose 2>&1 | grep -E "^--(compile_all|enable_asserts|load_vm|snapshot_kind|optimization_counter)" | head || true
  /usr/bin/time -f '%e s %M kB' "$gs" --snapshot_kind=app-jit --enable_mirrors=false --enable_asserts --compile_all \
    --load_vm_snapshot_data="$N/data.bin" --load_vm_snapshot_instructions="$N/text.bin" --load_isolate_snapshot_data="$N/data.bin" --load_isolate_snapshot_instructions="$N/text.bin" \
    --snapshot_data="$N/j/data.bin" --snapshot_text="$N/j/text.bin" "$N/all.dill" 2>&1 | tail -15 || true
  ls -l "$N/j"; test -s "$N/j/data.bin"
  printf '#!/bin/sh\nexec %s --snapshot-asset-path=%s --vm-snapshot-data=data.bin --vm-snapshot-instr=text.bin --isolate-snapshot-data=j/data.bin --isolate-snapshot-instr=j/text.bin "$@"\n' "$(grep 'flutter_tester$' "$T/files" | head -1 | cut -d' ' -f2)" "$N" > "$R/lab/jit_tester"; chmod +x "$R/lab/jit_tester"
  sed -E "s#lab/lab/snap_tester#lab/lab/jit_tester#" "$D/b.sh" > "$D/c.sh"
  env -i PATH="$PATH" bash "$D/c.sh" > "$T/c.out" 2>&1 || { tail -40 "$T/c.out" | cut -c1-300; return 1; }; tail -5 "$T/c.out"
  python3 "$AB" --name one_test_from_compiled_framework --pairs 20 --warmup 2 --a "env -i PATH=$PATH bash $D/b.sh" --b "env -i PATH=$PATH bash $D/c.sh"
  python3 "$AB" --name plain_against_compiled --pairs 12 --warmup 1 --a "env -i PATH=$PATH bash $D/a.sh" --b "env -i PATH=$PATH bash $D/c.sh"
  for v in a b c; do /usr/bin/time -f "$v: %e s, user %U, sys %S, %M kB" env -i PATH="$PATH" bash "$D/$v.sh" 2>&1 | tail -1 | tee -a "$S"; done
}
smoke check
section build build
section snapshot snapshot build
section jit jit snapshot
finish
