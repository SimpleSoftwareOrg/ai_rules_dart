#!/usr/bin/env bash
# Main against all of #368 #747 #760 #762 #763 #764 #765 #767 #768 in one tree ($HEAD).
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=900
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
bench() { (cd "$HEAD/rules_dart/tools" && bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- "$@"); }
A="$BASE" ; B="$HEAD"
gen() { [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"; for s in a b; do r=$A; [ $s = a ] || r=$B
    last 1 bench generate --libraries=2000 --lines=500000 --package-test --repo="$r" --out="$WS/k500$s"
    last 1 bench generate --libraries=5000 --repo="$r" --out="$WS/an$s"
    ws t$s "$r" --layers 50 --tests 400; ws c$s "$r" --layers 50 --bin
    (cd "$WS/t$s"; last 2 $BZ build --nobuild //...; $BZ shutdown); done; (cd "$HEAD/rules_dart/tools"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown); }
pair() { # NAME PAIRS WS CMD [PREP with @ for the workspace]
  python3 "$AB" --name "$1" --pairs "$2" --warmup 2 ${5:+--prep-a "${5//@/$WS/$3a}" --prep-b "${5//@/$WS/$3b}"} --a "cd $WS/$3a && $BZ $4" --b "cd $WS/$3b && $BZ $4"; }
stop() { for n in "$@"; do (cd "$WS/${n}a" && $BZ shutdown); (cd "$WS/${n}b" && $BZ shutdown); done; }
N='--define=n=$RANDOM$RANDOM'
analysis() { pair "analysis, 1,000 libraries and 400 tests" 12 t "build --nobuild $N //..."; stop t; pair "analysis, bench graph of 5,000 libraries" 10 an "build --nobuild $N //..."; stop an; }
heaps() { for i in 1 2; do for n in ta tb ana anb; do fresh_heap $n; done; done; }
k500() { T=//tests:t0_test; for s in a b; do cpu "cold build of $T, bench 500k graph, $s" "cd $WS/k500$s && $BZ build $T"; done
  pair "dart.body.500k" 12 k500 "build $T" "python3 $LAB/edit.py @/l0/p0_0/lib/x.dart body"; pair "dart.api.500k" 12 k500 "build $T" "python3 $LAB/edit.py @/l0/p0_0/lib/x.dart api"
  pair "no-op after an edit" 10 k500 "build $T"; for s in a b; do (cd "$WS/k500$s"; du -sm bazel-out/ | sed "s/^/- MB of bazel-out, $s: /"; find -L bazel-out/*/bin -type f | wc -l | sed "s/^/- files, $s: /"); done | tee -a "$GITHUB_STEP_SUMMARY"; stop k500; }
all() { for s in a b; do (cd "$WS/c$s"; last 3 $BZ build //...); done
  pair "all modules recompiled, 1,000 libraries and 2 binaries" 6 c 'build --@rules_dart//dart:extra_dart_defines=N=$RANDOM$RANDOM //...'
  pair "body edit, 1,000 libraries, //..." 12 c "build //..." "python3 $LAB/edit.py @/l0/p0_0/lib/x.dart body"; stop c; }
small() { for s in a b; do r=$A; [ $s = a ] || r=$B; ln -s "$r/rules_dart/e2e/dart_test" "$WS/s$s"; (cd "$WS/s$s"; last 3 $BZ build //:mathlib_test); done
  for k in body api; do pair "dart.$k.small" 15 s "build //:mathlib_test" "python3 $LAB/edit.py @/mathlib/lib/mathlib.dart $k 'int factorial(int n) {'"; done; stop s; }
smoke gen
section small small
section analysis analysis
section all all
section k500 k500
section heaps heaps
finish
