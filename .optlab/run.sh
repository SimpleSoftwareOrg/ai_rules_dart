#!/usr/bin/env bash
# D9: the SDK's `runtime_files` and `compile_files` take `bin/snapshots/dartdev*`, which also matches the DDC snapshots
# (dartdevc.dart.snapshot 64 MB, dartdevc_aot 16 MB on macOS). Branch v-nodevc names the two dartdev snapshots instead.
# main against it: a dart_test's runfiles (files, size, tar), `bazel test` of 20 tests; the tests that read the subsets.
set -euo pipefail
export SECTION_LIMIT=800 SMOKE_LIMIT=900
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; N="$HEAD/.optlab/abn.py"
ws() { # NAME REPO
  gen "$T/$1" "$2" --libraries=20 --lines=5000 --package-test > "$OUT/logs/gen-$1.log" 2>&1 || { tail -50 "$OUT/logs/gen-$1.log"; return 1; }
  cd "$T/$1"; bz build //tests:all; bz test //tests:all; grep '^Executed' "$LAST" | sed "s/^/$1: /" | tee -a "$SUM"
}
first() { # tests on v-nodevc passed in 49455996621 (85/85 of //dart/tests, e2e hello_world 4/4)
  git -C "$HEAD" worktree add --detach "$T/r-nodevc" origin/optlab/L3/v-nodevc > /dev/null
  ws pm "$BASE"; ws pn "$T/r-nodevc"
}
sizes() {
  local v d; for v in pm pn; do
    (cd "$T/$v" && bazel run --script_path="$T/rs-$v" //tests:t0_test > /dev/null 2>&1)
    d="$(cd "$T/$v" && bazel info execution_root 2>/dev/null)/$(cd "$T/$v" && bazel cquery //tests:t0_test --output=files 2>/dev/null | grep -v '\.' | head -1).runfiles"
    [ -d "$d" ] || d=$(find -L "$(cd "$T/$v" && bazel info output_path 2>/dev/null)" -maxdepth 5 -type d -name 't0_test.runfiles' | head -1)
    [ -d "$d" ] || { echo "no runfiles tree for t0_test: $(cd "$T/$v" && bazel cquery //tests:t0_test --output=files 2>/dev/null | tr '\n' ' ')"; return 1; }
    echo "$v: runfiles of //tests:t0_test: $(find -L "$d" -type f | wc -l) files, $(du -shL "$d" | cut -f1); SDK part: $(find -L "$d" -path '*dart_linux-x64*' -type f | wc -l) files, $(du -shLc $(find -L "$d" -path '*dart_linux-x64*' -type f) | tail -1 | cut -f1)" | tee -a "$SUM"
    find -L "$d" -path '*dart_linux-x64*' -type f -exec du -kL {} + | sort -rn | sed "s|$d/||; s/^/    /"
    echo "$d" > "$T/rf-$v"
  done
  python3 "$N" tar_test_runfiles 10 1 "main=tar -chf $T/a.tar -C $(cat "$T/rf-pm") ." "nodevc=tar -chf $T/b.tar -C $(cat "$T/rf-pn") ."
  local c="bazel test --nocache_test_results //tests:all"
  python3 "$N" test_20_of_20 8 1 "main=cd $T/pm && $c" "nodevc=cd $T/pn && $c"
  for v in pm pn; do (cd "$T/$v"; bazel shutdown); done
}
checks() {
  cd "$T/r-nodevc/rules_dart"
  tests $(bazel query 'filter("toolchain|dart_test|format|compile_wrapper|:kernel_test|aot_tools|dart_binary_test|runfiles|coverage_map", tests(//dart/tests:all))' 2>/dev/null)
  bazel shutdown
  cd "$T/r-nodevc/rules_dart/e2e/hello_world"; bz test //...; grep '^Executed' "$LAST" | sed "s/^/e2e hello_world: /" | tee -a "$SUM"
}
smoke first
section sizes sizes
finish
