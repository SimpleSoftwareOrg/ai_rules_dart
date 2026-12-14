#!/usr/bin/env bash
# Bundle 4, module compiler against main: E11 the outline written from the module's own libraries instead of a filter over everything loaded; E8a one pass over the carried modules; E7a a carried outline's digest from its index.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
declare -A SHA=([e11]=a62394c7a5abf21617566fc303a3cd2361895ccf [e8a]=b481dd95c4894dfa4c7971a7482fb075806757af [e7a]=bda079847086b90b8b88c7a9a3bcd09d05a32596)
DEF=--@rules_dart//dart:extra_dart_defines; declare -A REPO=([main]="$BASE")
for v in e11 e8a e7a; do git -C "$HEAD" worktree add --detach "$T/r-$v" "${SHA[$v]}" >/dev/null; REPO[$v]="$T/r-$v"; done
make() { gen "$T/$1" "${REPO[$1]}" --libraries=600 --lines=150000 --package-test; (cd "$T/$1"; bazel build //tests:all "${timing_flags[@]}" 2>&1 | tail -2); }
for v in main e11 e8a; do make $v; done
cd "$GITHUB_WORKSPACE"
all() { echo "cd $T/$1 && bazel build //tests:all $DEF=N=\$(date +%s%N) ${timing_flags[*]}"; }
ph() { for v in "$@"; do { echo "### phases of $v, every request since the start"; echo '```'; phases "$(cd "$T/$v"; bazel info output_base 2>/dev/null)" | grep -A3 module_compiler; echo '```'; } | tee -a "$SUM"; done; }
round1() { python3 "$HEAD/.optlab/abn.py" e11_e8a_modules_warm 10 1 "main=$(all main)" "e11=$(all e11)" "e8a=$(all e8a)"; free -m; ph main e11 e8a; }
round2() { python3 "$HEAD/.optlab/abn.py" e7a_modules_warm 8 1 "main=$(all main)" "e7a=$(all e7a)"; ph e7a; }
compare() {
  (cd "$T/main"; bazel build //tests:all $DEF=N=7 2>&1 | tail -1); digests "$T/sums-main" 2000 "$T/main" //tests:t0_test "$DEF=N=7" . | tee -a "$SUM"
  for v in "$@"; do (cd "$T/$v"; bazel build //tests:all $DEF=N=7 2>&1 | tail -1); digests "$T/sums-$v" 2000 "$T/$v" //tests:t0_test "$DEF=N=7" .
    grep -E '  \./(l[0-9]+|tests)/' "$T/sums-main" > "$T/x"; grep -E '  \./(l[0-9]+|tests)/' "$T/sums-$v" > "$T/y"; [ "$(wc -l < "$T/x")" -ge 2000 ]
    if cmp -s "$T/x" "$T/y"; then echo "$v: outputs identical to main's, $(wc -l < "$T/x") files"; else echo "$v: OUTPUTS DIFFER, $(diff "$T/x" "$T/y" | grep -c '^>') files"; diff "$T/x" "$T/y" | head -8; touch "$T/differ-$1"; fi | tee -a "$SUM"; done
  [ ! -e "$T/differ-$1" ]
}
out1() { compare e11 e8a; }; out2() { compare e7a; }
checks() { cd "$HEAD/rules_dart"; local p=//dart/private/tools; tests $p:module_compiler_test $p:module_closure_test $p:kernel_link_test //dart/tests:kernel_test //dart/tests/link_modules:all; }
section "E11 E8a: warm rebuild of 671 modules" round1
section "E11 E8a: outputs against main" out1
for v in e11 e8a; do (cd "$T/$v"; bazel shutdown); done
make e7a; cd "$GITHUB_WORKSPACE"
section "E7a: warm rebuild of 671 modules" round2
section "E7a: outputs against main" out2
(cd "$T/main"; bazel shutdown); (cd "$T/e7a"; bazel shutdown)
section "E11: tests" checks
sections
