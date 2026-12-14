#!/usr/bin/env bash
# One target that reads the five settings of a library module, in place of a dependency on each (B), on top of all patches of this lane (A).
export LAB="$HEAD/.optlab" SMOKE_LIMIT=500 SECTION_LIMIT=1100
. "$LAB/lib.sh"; . "$LAB/sections.sh"; export BZ; V="$RUNNER_TEMP/v"; mkdir -p "$V"
tiny() { cp -R "$HEAD" "$V/A"; (cd "$V/A" && git apply -R "$LAB/p/settings.patch"); ln -s "$HEAD" "$V/B"
  for n in A B; do ws s$n "$V/$n" --layers 2 --tests 2 --bin; (cd "$WS/s$n"; last 3 $BZ test //...; $BZ build --@rules_dart//dart:extra_dart_defines=K=1 //bin:kernel; find -L bazel-out/*/bin/l*/ bazel-out/*/bin/bin -type f \( -name '*.kmod' -o -name '*.koutline' -o -name '*.dill' \) | sort | xargs sha256sum > "$OUT/s$n.sha"; $BZ shutdown); done
  python3 "$LAB/same.py" "modules and kernels" "$OUT/sA.sha" "$OUT/sB.sha"; }
analysis() { for n in A B; do ws $n "$V/$n" --layers 150; (cd "$WS/$n"; last 2 $BZ build --nobuild //...); done
  python3 "$AB" --name "analysis, 3,000 libraries" --pairs 16 --warmup 3 --a "$(analyze A)" --b "$(analyze B)"; for n in A B; do (cd "$WS/$n" && $BZ shutdown); done
  for i in 1 2 3; do for n in A B; do fresh_heap $n; done; done; }
tests() { bash "$LAB/x/tests.sh"; }
smoke tiny
section analysis analysis
section tests tests
finish
