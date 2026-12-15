#!/usr/bin/env bash
# #786 for workspace packages, on H37's 301-package workspace: every test has `defines = ["API=..."]`, and one mid package
# (mid59) reads API, so 14 libraries have it in their closure. Both workspaces on this branch's rules (#786's prototype):
# A: workspace libraries keep env_keys "*" (as #786 was filed); B: each library states its env_keys as Gazelle or a project
# scan would write them. Then (task 5) on A: a new unused public function in core0, twice: which tests ran with which
# inputs changed, and which kernel spawns ended with the same bytes.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" SMOKE_LIMIT=400 SECTION_LIMIT=1000
. "$L/sections.sh"
say() { tee -a "$S"; }
check() {
  python3 -m py_compile "$L/scale.py" "$L/count.py" "$L/tests_why.py"
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  python3 "$L/scale.py" "$T/ws_a" "$HEAD" --define API=1 --reader mid59 | say
  python3 "$L/scale.py" "$T/ws_b" "$HEAD" --define API=1 --reader mid59 --env-keys
  local v; for v in a b; do cd "$T/ws_$v"; last 1 bazel build --nobuild //packages/...; done
}
first() {
  local v; for v in a b; do
    cd "$T/ws_$v"; local s=$SECONDS
    last 3 bazel test //packages/... --test_output=errors
    echo "$v: clean build and test of 300 tests $((SECONDS - s)) s; $(grep -ho 'tests="[0-9]*" failures="[0-9]*"' bazel-testlogs/packages/*/*/test.xml | sort | uniq -c | tr '\n' ' ')" | say
  done
}
value() { # WORKSPACE [VALUE]: another value of API in every test
  local n="${2:-$RANDOM$RANDOM}"; sed -i "s/defines = \[\"API=[^\"]*\"\]/defines = [\"API=$n\"]/" "$1"/packages/*/BUILD.bazel
}
export -f value
same() { # VALUE: the 300 test kernels of A and B, byte for byte
  local v n=0 d=0 f; for v in a b; do value "$T/ws_$v" "$1"; (cd "$T/ws_$v" && last 1 bazel build //packages/...); done
  for f in "$T"/ws_a/bazel-bin/packages/*/t0_test.dill; do n=$((n + 1)); cmp -s "$f" "${f/ws_a/ws_b}" || { d=$((d + 1)); echo "differs: $f"; }; done
  echo "API=$1: $n test kernels (each its entry linked with its closure's modules), $d differ between A and B" | say
  [ "$n" = 300 ] && [ "$d" = 0 ]
}
spawns() {
  local v; for v in a b; do
    cd "$T/ws_$v"; value "$T/ws_$v"
    last 3 bazel test //packages/... --execution_log_json_file="$T/x.json"; python3 "$L/count.py" "$v: a new value of API in every test" "$T/x.json" | say
  done
  same 7; same 12345
}
timing() {
  python3 "$AB" --name all_300_tests_after_a_new_value --pairs 5 --warmup 0 --prep-a "value $T/ws_a" --prep-b "value $T/ws_b" \
    --a "cd $T/ws_a && bazel test //packages/..." --b "cd $T/ws_b && bazel test //packages/..."
}
analysis() {
  python3 "$AB" --name analysis_301_packages --pairs 8 --warmup 1 --a "cd $T/ws_a && bazel build --nobuild --define=n=\$RANDOM\$RANDOM //packages/..." --b "cd $T/ws_b && bazel build --nobuild --define=n=\$RANDOM\$RANDOM //packages/..."
}
unused() { # task 5, on A: a new unused public function in core0, twice
  cd "$T/ws_a"; local i
  for i in 1 2; do
    echo "int unused$RANDOM$i() => 1;" >> packages/core0/lib/src/f4.dart
    local s=$SECONDS; last 2 bazel test //packages/... --execution_log_json_file="$T/u$i.json"
    echo "new unused public function in core0 ($i): $((SECONDS - s)) s" | say; python3 "$L/count.py" "  spawns" "$T/u$i.json" | say
  done
  python3 "$L/tests_why.py" "second unused function against the first" "$T/u1.json" "$T/u2.json" | say
}
smoke check
section first first
section spawns spawns first
section timing timing first
section unused unused first
section analysis analysis first
for v in a b; do (cd "$T/ws_$v" && bazel shutdown) || true; done
finish
