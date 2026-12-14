#!/usr/bin/env bash
# Main against the recommended set (#368 #747 #760 #762 #763 #764 #767 #768, so without #765), and against it without #760.
export LAB="$HEAD/.optlab" SMOKE_LIMIT=900 SECTION_LIMIT=900
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"; ALL="main rec rec-no760"
rr() { python3 "$LAB/rr.py" "$@"; }
stop() { local a; for a in $ALL; do (cd "$WS/$1$a" && $BZ shutdown); done; }
trees() { local a; for a in $ALL; do git -C "$HEAD" worktree add -q --detach "$V/$a" ead7f08ee; [ $a = main ] || git -C "$V/$a" apply "$LAB/p/$a.patch"; done
  for a in $ALL; do ws s$a "$V/$a" --layers 2 --tests 2 --bin; (cd "$WS/s$a"; last 3 $BZ test //...; $BZ shutdown); done
  [ -e "$HEAD/rules_dart/tools/.bazelversion" ] || cp "$HEAD/rules_dart/.bazelversion" "$HEAD/rules_dart/tools/"
  for a in $ALL; do (cd "$HEAD/rules_dart/tools"; last 1 bazel --output_base="$RUNNER_TEMP/tooling" run //perf:bench -- generate --libraries=2000 --lines=500000 --package-test --repo="$V/$a" --out="$WS/k$a"); done; (cd "$HEAD/rules_dart/tools"; bazel --output_base="$RUNNER_TEMP/tooling" shutdown); }
analysis() { local a c=(); for a in $ALL; do ws t$a "$V/$a" --layers 50 --tests 400; (cd "$WS/t$a"; last 2 $BZ build --nobuild //...); c+=("$a=$(analyze t$a)"); done
  rr "analysis, 1,000 libraries and 400 tests" 12 8 "${c[@]}"; for a in $ALL; do say "- $a: heap after gc $(heap t$a)"; done; stop t; }
k500() { local a k c T=//tests:t0_test; for a in $ALL; do cpu "cold build of $T, bench 500k graph, $a" "cd $WS/k$a && $BZ build $T"; done
  for k in body api; do c=(); for a in $ALL; do c+=("$a=python3 $LAB/edit.py $WS/k$a/l0/p0_0/lib/x.dart $k;;;cd $WS/k$a && $BZ build $T"); done; rr "dart.$k.500k" 12 4 "${c[@]}"; done
  for a in $ALL; do (cd "$WS/k$a"; say "- $a: bazel-out $(du -sm bazel-out/ | cut -f1) MB, $(find -L bazel-out/*/bin -type f | wc -l) files"); done; stop k; }
every() { local a c=(); for a in $ALL; do ws c$a "$V/$a" --layers 25 --tests 50 --bin; (cd "$WS/c$a"; last 3 $BZ build //...); c+=("$a=cd $WS/c$a && $BZ build --@rules_dart//dart:extra_dart_defines=N=\$RANDOM\$RANDOM //..."); done
  rr "all modules recompiled, 500 libraries, 50 tests, 2 binaries" 6 1 "${c[@]}"; stop c; }
smoke trees
section analysis analysis
section k500 k500
section every every
finish
