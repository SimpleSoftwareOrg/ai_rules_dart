#!/usr/bin/env bash
# One worker process publishes the outline copies of all modules (B) in place of a bash and a cp for each (A, main).
export LAB="$HEAD/.optlab" SMOKE_LIMIT=420 SECTION_LIMIT=1000
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ
v() { [ "$1" = A ] && echo "$BASE" || echo "$HEAD"; }
sums() { (cd "$WS/$1"; find -L bazel-out/*/bin/l*/ bazel-out/*/bin/bin -type f \( -path '*.kmod/*' -o -path '*.koutline/*' -o -path '*.klib/*' -o -name '*.dill' \) | sort | xargs sha256sum > "$OUT/$1.sha"); }
tiny() { local n; for n in A B; do ws s$n "$(v $n)" --layers 3 --files 3 --tests 2 --bin; (cd "$WS/s$n"; last 5 $BZ test //... //bin:kernel); sums s$n; (cd "$WS/s$n"; $BZ shutdown); done; python3 "$LAB/same.py" "60 libraries" "$OUT/sA.sha" "$OUT/sB.sha"; }
cold() { local n; for n in A B; do ws $n "$(v $n)" --layers 25 --files 3 --bin; (cd "$WS/$n"; last 2 $BZ build //bin:kernel); sums $n; done; python3 "$LAB/same.py" "500 libraries" "$OUT/A.sha" "$OUT/B.sha"
  python3 "$AB" --name "first build, 500 libraries, 1 kernel" --pairs 8 --warmup 1 --prep-a "cd $WS/A && $BZ clean" --prep-b "cd $WS/B && $BZ clean" --a "cd $WS/A && $BZ build //bin:kernel" --b "cd $WS/B && $BZ build //bin:kernel"
  for n in A B; do (cd "$WS/$n"; $BZ clean); cpu "first build, $n" "cd $WS/$n && $BZ build //bin:kernel"; (cd "$WS/$n"; ps -eo rss,args --sort=-rss | grep -- "--publish-outlines" | grep -v grep | head -3 | cut -c1-120 || true); done; }
edit() { e() { echo "printf '\nint b%s() => 1;\n' \$RANDOM\$RANDOM >> $WS/$1/l0/p0_0/lib/x.dart"; }
  python3 "$AB" --name "a new public function at the bottom of 500 libraries" --pairs 14 --warmup 2 --prep-a "$(e A)" --prep-b "$(e B)" --a "cd $WS/A && $BZ build //bin:kernel" --b "cd $WS/B && $BZ build //bin:kernel"
  for n in A B; do (cd "$WS/$n" && $BZ shutdown); done; }
tests() { local bad=0; cd "$HEAD/rules_dart"; last 10 $BZ test --keep_going --test_output=errors -- //dart/tests:all //dart/tests/link_modules:all //dart/private/tools:module_compiler_test || bad=1; $BZ shutdown; return $bad; }
smoke tiny
section cold cold
section edit edit cold
section tests tests
finish
