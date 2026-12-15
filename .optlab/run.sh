#!/usr/bin/env bash
# D3 (item 4): do the gains keep adding up? main, the nine patches of #377 (branch all9), and those nine with #788, #789,
# #803 and #804 on top ($HEAD, branch all13), in one job: the bench flows dart.body/api/test.500k (2,000 libraries,
# 500,000 lines, 20 tests), the outputs of each, and a jit-snapshot dart_binary over 600 libraries after a leaf edit.
set -euo pipefail
export SECTION_LIMIT=700 SMOKE_LIMIT=900
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
cd "$GITHUB_WORKSPACE"; E="$HEAD/.optlab/bedit.py"; N="$HEAD/.optlab/abn.py"
repo() { case $1 in main) echo "$BASE";; nine) echo "$T/r-nine";; all) echo "$HEAD";; esac; }
mk() { # NAME VARIANT TARGET FLAGS...
  local n=$1 r; r=$(repo "$2"); local t=$3; shift 3; gen "$T/$n" "$r" "$@" > "$OUT/logs/gen-$n.log" 2>&1 || { tail -50 "$OUT/logs/gen-$n.log"; return 1; }
  python3 "$E" "$T/$n" none; cd "$T/$n"; local s=$SECONDS; bz build --disk_cache="$T/dc-$n" "$t"; echo "$n: first build $((SECONDS-s)) s, tools included" | tee -a "$SUM"; rm -rf "$T/dc-$n"; cd "$GITHUB_WORKSPACE"
}
small() { git -C "$HEAD" worktree add --detach "$T/r-nine" origin/optlab/L3/all9 > /dev/null; mk s20 all //tests:all --libraries=20 --package-test; (cd "$T/s20"; last 2 bazel test --test_output=errors //tests:t0_test; bazel shutdown); }
make_big() { local v; for v in main nine all; do mk "$v" "$v" //tests:all --libraries=2000 --lines=500000 --package-test; done; df -h "$T" | tail -1; free -m; }
c() { echo "python3 $E $T/$1 $2 && cd $T/$1 && bazel $3 $4"; }
body() { python3 "$N" dart_body_500k 12 2 "main=$(c main body build //tests:t0_test)" "nine=$(c nine body build //tests:t0_test)" "all=$(c all body build //tests:t0_test)"; }
api() { python3 "$N" dart_api_500k 12 2 "main=$(c main api build //tests:t0_test)" "nine=$(c nine api build //tests:t0_test)" "all=$(c all api build //tests:t0_test)"; free -m; }
tst() { local q="test --test_output=errors"; python3 "$N" dart_test_500k 6 1 "main=$(c main body "$q" //tests:all)" "nine=$(c nine body "$q" //tests:all)" "all=$(c all body "$q" //tests:all)"; }
same() { # what each build leaves from the same text
  local v; for v in main nine all; do python3 "$E" "$T/$v" none; (cd "$T/$v"; bz build //tests:all); digests "$T/sums-$v" 2000 "$T/$v" //tests:t0_test "" .; done
  python3 - "$T/sums-main" "$T/sums-nine" "$T/sums-all" <<'PY' | tee -a "$SUM"
import sys, collections
m, n, a = ({l[66:].strip(): l[:64] for l in open(f)} for f in sys.argv[1:])
for name, x, y in (("main against all", m, a), ("nine against all", n, a)):
    C = collections.Counter()
    for p in x.keys() | y.keys(): C["identical" if x.get(p) == y.get(p) else "different" if p in x and p in y else "only first" if p in x else "only second"] += 1
    print(f"{name}: {dict(C)}"); [print("- differs:", p) for p in sorted(p for p in x if p in y and x[p] != y[p])[:8]]
PY
}
jit() {
  local v; for v in main nine all; do (cd "$T/$v"; bazel shutdown); done
  for v in main nine all; do mk "j$v" "$v" //bin:jit --libraries=600 --lines=150000 --binary; done
  python3 "$N" jit_snapshot_600_body 10 1 "main=$(c jmain body build //bin:jit)" "nine=$(c jnine body build //bin:jit)" "all=$(c jall body build //bin:jit)"
  for v in main nine all; do python3 "$E" "$T/j$v" none; (cd "$T/j$v"; echo "$v prints: $(bazel run //bin:jit 2>/dev/null | tail -1)" | tee -a "$SUM"); done
}
checks() { cd "$HEAD/rules_dart"; local p=//dart/private/tools; tests $p:module_compiler_test $p:module_closure_test $p:kernel_link_test //dart/tests:kernel_test //dart/tests:dart_binary_test //dart/tests/link_modules:all; }
smoke small
section build make_big
section body body build
section api api build
section test tst build
section same same build
section jit jit
section tests checks
finish
