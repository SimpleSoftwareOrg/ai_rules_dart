#!/usr/bin/env bash
# What a dart_test costs in analysis beyond #368 (t0 = main + #368): a = the closure less the base's modules as a set difference, b = the
# closure as it is, c = no .coverage_generated without coverage, d = one platform dependency in place of nine, all = b + c + d ($HEAD).
export LAB="$HEAD/.optlab" SMOKE_LIMIT=600 SECTION_LIMIT=900
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"
G="--layers 50 --tests 400"; ARMS="t0 e15a e15b e16 e17"
stop() { for n in "$@"; do (cd "$WS/$n" && $BZ shutdown); done; }
trees() { for a in $ARMS; do git -C "$HEAD" worktree add -q --detach "$V/$a" b26ed6edf; git -C "$V/$a" apply "$LAB/p/t0.patch"; [ $a = t0 ] || git -C "$V/$a" apply "$LAB/p/$a.patch"; done; ln -s "$HEAD" "$V/all"
  for a in $ARMS all; do ws "$a" "$V/$a" $G; (cd "$WS/$a"; last 2 $BZ build --nobuild //...; $BZ shutdown); done; }
analysis() { for b in all e15a e15b e16 e17; do python3 "$AB" --name "analysis, 1,000 libraries, 400 tests, t0 against $b" --pairs 14 --warmup 3 --a "$(analyze t0)" --b "$(analyze $b)"; stop $b; done; stop t0; }
heaps() { for i in 1 2 3; do for a in t0 e15a e15b e16 all; do fresh_heap $a; done; done; }
# The links of 100 tests after an edit at the bottom of 500 libraries.
links() { for a in t0 all; do ws l$a "$V/$a" --layers 25 --tests 100; (cd "$WS/l$a"; last 3 $BZ build --disk_cache="$RUNNER_TEMP/dc" //...; say "- $a: $($BZ aquery --noinclude_commandline --output=summary 'deps(//...)' 2>/dev/null | head -1)"
    find -L bazel-out/*/bin/l*/ -name '*.vm_test.vm.app.dill' | sort | xargs sha256sum > "$OUT/l$a.sha"); done; python3 "$LAB/same.py" "test kernels" "$OUT/lt0.sha" "$OUT/lall.sha"
  for n in lt0 lall; do sed 's/ .*precompiled/ /' "$OUT/$n.sha" | sort > "$OUT/$n.s"; done; cmp "$OUT/lt0.s" "$OUT/lall.s" && say "- 100 test kernels identical"
  e() { echo "printf '\nint _b%s() => 1;\n' \$RANDOM\$RANDOM >> $WS/$1/l0/p0_0/lib/x.dart"; }
  python3 "$AB" --name "body edit at the bottom, 100 tests linked again" --pairs 12 --warmup 2 --prep-a "$(e lt0)" --prep-b "$(e lall)" --a "cd $WS/lt0 && $BZ build //..." --b "cd $WS/lall && $BZ build //..."
  (cd "$WS/lall"; last 4 $BZ test //l24/... //l0/...); stop lt0 lall; }
suite() { cd "$HEAD/rules_dart"; last 8 $BZ test --keep_going --test_output=errors -- //dart/tests:all //dart/tests/coverage_map_fixture/... //dart/tests/link_modules:all //dart/private/tools:test_runner_coverage_test
  last 8 $BZ coverage --test_output=errors //dart/tests/coverage_map_fixture/...; $BZ shutdown; }
cov() { cd "$HEAD/rules_dart/e2e/coverage"; last 8 $BZ coverage --test_output=errors //...; $BZ shutdown; }
smoke trees
section analysis analysis
section links links
section heaps heaps
section cov cov
section suite suite
finish
