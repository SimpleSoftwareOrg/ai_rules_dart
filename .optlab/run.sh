#!/usr/bin/env bash
# D8: the test runner's app-JIT snapshot is trained with `runner.dill --precompiled=... <test>` only, while every test
# passes `--reporter=expanded --timeout=... --file-reporter=json:<report>`: the JSON file reporter's code is not in the
# snapshot and may be JIT-compiled by every test. Branch v-trainjson trains with those flags. main against it: the VM of
# one test alone (20 reps) with the compile events of its isolates, and `bazel test` of the 20 tests of a 20-library
# graph (10 rounds); then the snapshot's own tests.
set -euo pipefail
export SECTION_LIMIT=700 SMOKE_LIMIT=900
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; N="$HEAD/.optlab/abn.py"
ws() { # NAME REPO
  gen "$T/$1" "$2" --libraries=20 --lines=5000 --package-test > "$OUT/logs/gen-$1.log" 2>&1 || { tail -50 "$OUT/logs/gen-$1.log"; return 1; }
  cd "$T/$1"; bz build //tests:all; bz run --script_path="$T/$1.sh" //tests:t0_test; bz test //tests:all; grep '^Executed' "$LAST" | sed "s/^/$1: /" | tee -a "$SUM"
}
first() {
  git -C "$HEAD" worktree add --detach "$T/r-train" origin/optlab/L3/v-trainjson > /dev/null
  ws pm "$BASE"; ws pt "$T/r-train"
}
vm() { python3 "$HEAD/.optlab/runnerjit.py" 20 "main=$T/pm:$T/pm.sh" "train=$T/pt:$T/pt.sh"; }
suite() {
  local c="bazel test --nocache_test_results //tests:all"
  python3 "$N" test_20_of_20 10 1 "main=cd $T/pm && $c" "train=cd $T/pt && $c"
  for v in pm pt; do (cd "$T/$v"; bazel shutdown); done
}
checks() { cd "$T/r-train/rules_dart"; tests //dart/private/tools:app_jit_snapshot_test $(bazel query 'filter("dart_test_runner|test_runner_snapshot", tests(//dart/tests:all))' 2>/dev/null); }
smoke first
section vm vm
section suite suite
section tests checks
finish
