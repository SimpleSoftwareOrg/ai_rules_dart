#!/usr/bin/env bash
# Modules of external repositories (pub packages) publish their outline without the copy action (B), against main (A).
export LAB="$HEAD/.optlab" SMOKE_LIMIT=400 SECTION_LIMIT=1000
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
v() { [ "$1" = A ] && echo "$BASE" || echo "$HEAD"; }
mk() { ws g$1$2 "$(v $2)" --layers $3 --files 3; python3 "$LAB/root.py" "$WS/r$1$2" "$WS/g$1$2" "$(v $2)"; }
sums() { (cd "$WS/$1"; find -L bazel-bin/ -type f \( -path '*.kmod/*' -o -path '*.koutline/*' -o -path '*.klib/*' -o -name '*.dill' \) | sort | xargs sha256sum > "$OUT/$1.sha"); }
tiny() { local n; for n in A B; do mk s $n 3; (cd "$WS/rs$n"; last 4 $BZ build //:kernel; $BZ aquery --noinclude_commandline --output=summary 'deps(//:kernel)' 2>/dev/null | grep -E "Dart|total" ); sums rs$n; (cd "$WS/rs$n"; $BZ shutdown); done
  python3 "$LAB/same.py" "outputs of 60 external libraries" "$OUT/rsA.sha" "$OUT/rsB.sha"; }
cold() { local n; for n in A B; do mk "" $n 25; (cd "$WS/r$n"; last 2 $BZ build //:kernel); sums r$n; done; python3 "$LAB/same.py" "outputs of 500 external libraries" "$OUT/rA.sha" "$OUT/rB.sha"
  python3 "$AB" --name "first build, 500 external libraries, 1 kernel" --pairs 8 --warmup 1 --prep-a "cd $WS/rA && $BZ clean" --prep-b "cd $WS/rB && $BZ clean" --a "cd $WS/rA && $BZ build //:kernel" --b "cd $WS/rB && $BZ build //:kernel"; }
edit() { # what is lost: a body edit in a module that is an external repository (a local override)
  e() { echo "printf '\nint _b%s() => 1;\n' \$RANDOM\$RANDOM >> $WS/g$1/l0/p0_0/lib/src/f1.dart"; }
  python3 "$AB" --name "body edit at the bottom of 500 external libraries" --pairs 12 --warmup 2 --prep-a "$(e A)" --prep-b "$(e B)" --a "cd $WS/rA && $BZ build //:kernel" --b "cd $WS/rB && $BZ build //:kernel"
  for n in A B; do (cd "$WS/r$n" && $BZ shutdown); done; }
tests() { local bad=0; cd "$HEAD/rules_dart"; last 10 $BZ test --keep_going --test_output=errors -- //dart/tests:all //dart/tests/link_modules:all || bad=1; $BZ shutdown
  cd "$HEAD/rules_flutter"; last 12 $BZ test --keep_going --test_output=errors -- //flutter/tests:scc_module_test //flutter/tests:kernel_target_modular_test //flutter/tests:unused_inputs_test //flutter/tests:registrant_twin_test //flutter/tests:layering_test || bad=1; $BZ shutdown; return $bad; }
smoke tiny
section cold cold
section edit edit cold
section tests tests
finish
