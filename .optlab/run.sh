#!/usr/bin/env bash
# Bundle 4, module compiler against main: E11 the outline written from the module's own libraries instead of a filter over everything loaded; E8a one pass over the carried modules; E7a a carried outline's digest from its index.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
declare -A SHA=([e11]=a62394c7a5abf21617566fc303a3cd2361895ccf [e8a]=b481dd95c4894dfa4c7971a7482fb075806757af [e7a]=bda079847086b90b8b88c7a9a3bcd09d05a32596)
DEF=--@rules_dart//dart:extra_dart_defines; declare -A REPO=([main]="$BASE")
for v in e11 e8a e7a; do git -C "$HEAD" worktree add --detach "$T/r-$v" "${SHA[$v]}" >/dev/null; REPO[$v]="$T/r-$v"; done
F="--libraries=600 --lines=150000 --package-test"
for v in main e11 e8a; do arm $v "${REPO[$v]}" $F; done
cd "$GITHUB_WORKSPACE"
all() { echo "cd $T/$1 && bazel build //tests:all $DEF=N=\$(date +%s%N) ${timing_flags[*]}"; }
ph() { for v in "$@"; do { echo "### phases of $v, every request since the start"; echo '```'; phases "$(cd "$T/$v"; bazel info output_base 2>/dev/null)" | grep -A3 module_compiler; echo '```'; } | tee -a "$SUM"; done; }
rounds() { local n=$1 k=$2 a=() v; shift 2; need main; for v in $(alive "$@"); do a+=("$v=$(all "$v")"); done; python3 "$HEAD/.optlab/abn.py" "$n" "$k" 1 "${a[@]}"; free -m; ph $(alive "$@"); }
round1() { rounds e11_e8a_modules_warm 10 main e11 e8a; }
round2() { rounds e7a_modules_warm 8 main e7a; }
compare() { # variants: every file of the generated packages against main's
  # `set -e` is off where this is called with `||`: every step says what its failure means.
  need main && (cd "$T/main" && bz build //tests:all $DEF=N=7) && digests "$T/sums-main" 2000 "$T/main" //tests:t0_test "$DEF=N=7" . || return 1
  grep -E '  \./(l[0-9]+|tests)/' "$T/sums-main" > "$T/x"; [ "$(wc -l < "$T/x")" -ge 2000 ] || { echo "only $(wc -l < "$T/x") files of main"; return 1; }
  local v bad=0
  for v in "$@"; do
    if ! (need "$v" && cd "$T/$v" && bz build //tests:all $DEF=N=7 && digests "$T/sums-$v" 2000 "$T/$v" //tests:t0_test "$DEF=N=7" .); then echo "$v: outputs not compared, see the log" | tee -a "$SUM"; bad=1; continue; fi
    grep -E '  \./(l[0-9]+|tests)/' "$T/sums-$v" > "$T/y"
    if cmp -s "$T/x" "$T/y"; then echo "$v: outputs identical to main's, $(wc -l < "$T/x") files" | tee -a "$SUM"; else echo "$v: OUTPUTS DIFFER, $(diff "$T/x" "$T/y" | grep -c '^>') files" | tee -a "$SUM"; diff "$T/x" "$T/y" | head -8 || true; bad=1; fi
  done
  return $bad
}
out1() { compare e11 e8a; }; out2() { compare e7a; }
checks() { cd "$HEAD/rules_dart"; local p=//dart/private/tools; tests $p:module_compiler_test $p:module_closure_test $p:kernel_link_test //dart/tests:kernel_test //dart/tests/link_modules:all; }
section "E11 E8a: warm rebuild of 671 modules" round1
section "E11 E8a: outputs against main" out1
for v in e11 e8a; do (cd "$T/$v" && bazel shutdown) || true; done
arm e7a "${REPO[e7a]}" $F; cd "$GITHUB_WORKSPACE"
section "E7a: warm rebuild of 671 modules" round2
section "E7a: outputs against main" out2
for v in main e7a; do (cd "$T/$v" && bazel shutdown) || true; done
section "E11: tests" checks
sections
