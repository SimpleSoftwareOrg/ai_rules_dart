#!/usr/bin/env bash
# The analysis of a target names the summaries it never read as unused inputs (B), against main (A).
export LAB="$HEAD/.optlab" SMOKE_LIMIT=780 SECTION_LIMIT=700
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
X="--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=dart_analyze"
v() { [ "$1" = A ] && echo "$BASE" || echo "$HEAD"; }
runs() { grep -h "processes" "$1" | tail -1; }
tiny() { local a; for a in A B; do ws s$a "$(v $a)" --layers 3 --files 3 --tests 2 --bin
  python3 "$LAB/edits.py" smoke-$a "$WS/s$a" "$BZ" --lint --only "new public,body of a public"; (cd "$WS/s$a" && $BZ shutdown); done; }
A() { ws A "$BASE" --layers 10 --files 3 --tests 20 --bin; python3 "$LAB/edits.py" main "$WS/A" "$BZ" --lint --only "$EDITS"; }
B() { ws B "$HEAD" --layers 10 --files 3 --tests 20 --bin; python3 "$LAB/edits.py" unused-list "$WS/B" "$BZ" --lint --only "$EDITS"; }
EDITS="doc comment,body of a public,body of a private,new public,new private,const nobody,const one,new file and its,new import of a declared,new dependency in BUILD, imported"; export EDITS
pairs() { local n; for n in A B; do (cd "$WS/$n" && $BZ shutdown); done
  python3 "$AB" --name "lint after a new or removed public function in a leaf, 200 libraries" --pairs 12 --warmup 3 --prep-a "python3 $LAB/flip.py $WS/A" --prep-b "python3 $LAB/flip.py $WS/B" --a "cd $WS/A && $BZ build $X //..." --b "cd $WS/B && $BZ build $X //..."; }
breaks() { # a change that breaks the users of the leaf fails in both arms, with the same findings; a body edit in a user keeps it so
  local n; for n in A B; do ( cd "$WS/$n"; f=l0/p0_0/lib/x.dart; u=l1/p1_0/lib/x.dart; cp $f $RUNNER_TEMP/f; cp $u $RUNNER_TEMP/u
    $BZ build $X //... > /dev/null 2>&1
    sed -i 's/^int f(int x) {/int f(String x) {/; s/_memo\[x\]/_memo[x.length]/g; s/\.id + x;/.id + x.length;/; s/g\([12]\)(x)/g\1(x.length)/g' $f
    if $BZ build --keep_going $X //... > "$OUT/break-$n.log" 2>&1; then echo "$n: the break was not seen"; tail -50 "$OUT/break-$n.log"; exit 1; fi
    cp $RUNNER_TEMP/f $f; sed -i 's/  return _memo\[x\] = acc;/  acc += 2;\n  return _memo[x] = acc;/' $u; $BZ build $X //... > /dev/null 2>&1
    sed -i 's/^int f(int x) {/int f(int x, int y) {/' $f
    if $BZ build --keep_going $X //... > "$OUT/break2-$n.log" 2>&1; then echo "$n: the second break was not seen"; exit 1; fi
    cp $RUNNER_TEMP/f $f; cp $RUNNER_TEMP/u $u; last 2 $BZ build $X //...; grep -hoE "^ +(error|warning|info) - .*" "$OUT/break-$n.log" "$OUT/break2-$n.log" | sort > "$OUT/found-$n.txt" ); wc -l "$OUT/found-$n.txt"; done
  diff "$OUT/found-A.txt" "$OUT/found-B.txt"; [ -s "$OUT/found-A.txt" ]; }
cold() { local n; for n in A B; do ws c$n "$(v $n)" --layers 5 --files 3; (cd "$WS/$n" && $BZ shutdown); done
  python3 "$AB" --name "first lint of 100 libraries" --pairs 5 --warmup 1 --prep-a "cd $WS/cA && $BZ clean" --prep-b "cd $WS/cB && $BZ clean" --a "cd $WS/cA && $BZ build $X //..." --b "cd $WS/cB && $BZ build $X //..."; for n in A B; do (cd "$WS/c$n" && $BZ shutdown); done; }
tests() { cd "$HEAD/rules_dart"; local rc=0 t d
  $BZ build //dart/private/tools:analysis_cache_test >/dev/null 2>&1 || true; d=$(find -L "$($BZ info output_base 2>/dev/null)/external" -maxdepth 4 -type f -name dart -path '*/bin/dart' 2>/dev/null | head -1); say "- formatter: $d"
  "$d" format dart/private/tools/analyzer_summary.dart dart/private/tools/analysis_cache_test.dart || true; git diff > "$OUT/format.diff"; cat "$OUT/format.diff" | tee -a "$GITHUB_STEP_SUMMARY"; say "- lines the formatter changed: $(grep -c '^[-+][^-+]' "$OUT/format.diff")"
  (cd "$BASE/rules_dart" && say "- on main: $($BZ --output_base="$RUNNER_TEMP/obm" build //dart/tests:dart_analysis_test_direct_subject 2>&1 | grep -E 'ERROR|completed|info -' | head -4 | paste -sd' ' -)"; $BZ --output_base="$RUNNER_TEMP/obm" shutdown)
  t=$($BZ query 'kind(test, //dart/private/tools:all)' 2>/dev/null | grep -iE "analy|worker"; $BZ query 'kind(test, //dart/tests:all)' 2>/dev/null | grep -iE "analy|lint|summary|format" | grep -v dart_analysis_test_direct)
  $BZ test --keep_going --test_output=errors -- $t > "$OUT/tests.log" 2>&1 || rc=$?; grep -E "PASSED|FAILED|NO STATUS|Executed|ERROR" "$OUT/tests.log" || true; [ $rc = 0 ] || tail -n 250 "$OUT/tests.log"; $BZ shutdown; return $rc; }
smoke tiny
section main A
section list B
section tests tests
section pairs pairs main list
section breaks breaks main list
section cold cold
finish
