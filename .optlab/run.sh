#!/usr/bin/env bash
# E2: an executable that links its modules does not run the libraries' own import check actions: each module compile ran the same check.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
for s in "A $BASE" "B $HEAD"; do set -- $s; ws $1 $2 --layers 20 --bin; done
b() { echo "cd $WS/$1 && $BZ build --@rules_dart//dart:extra_dart_defines=N=\$RANDOM\$RANDOM //bin:$2"; }
for n in A B; do for t in kernel exe; do (cd "$WS/$n" && $BZ build --disk_cache="$RUNNER_TEMP/dc" //bin:$t 2>&1 | tail -3); done; done
for i in 1 2 3; do for n in A B; do cpu "all modules recompiled, 400 libraries, //bin:kernel, $n" "$(b $n kernel)"; done; done
python3 "$AB" --name "all modules recompiled, 400 libraries, //bin:kernel" --pairs 7 --warmup 0 --a "$(b A kernel)" --b "$(b B kernel)"
python3 "$AB" --name "the same, //bin:exe (fastbuild, linked modules)" --pairs 5 --warmup 0 --a "$(b A exe)" --b "$(b B exe)"
for n in A B; do (cd "$WS/$n"; for t in kernel exe; do $BZ build //bin:$t 2>/dev/null; cp -L bazel-bin/bin/$([ $t = exe ] && echo exe || echo kernel.dill) "$RUNNER_TEMP/$n.$t"; done); done
for t in kernel exe; do cmp "$RUNNER_TEMP/A.$t" "$RUNNER_TEMP/B.$t" && say "- //bin:$t identical"; done
e() { echo "printf '\nvoid e() { print(%s); }\n' \$RANDOM\$RANDOM > $WS/$1/l0/p0_0/lib/e.dart; sed -i '/e.dart/d' $WS/$1/l0/p0_0/lib/x.dart; sed -i \"1i export 'e.dart';\" $WS/$1/l0/p0_0/lib/x.dart"; }
python3 "$AB" --name "body edit of a leaf, //bin:kernel" --pairs 12 --warmup 2 --prep-a "$(e A)" --prep-b "$(e B)" --a "cd $WS/A && $BZ build //bin:kernel" --b "cd $WS/B && $BZ build //bin:kernel"
for n in A B; do (cd "$WS/$n" && $BZ shutdown); done
# A violation below a linking executable is still refused, by the module compile, with the same line.
python3 - "$WS" <<'P'
import sys, os
for n in "AB":
    d = f"{sys.argv[1]}/{n}/bad"; os.makedirs(d + "/lib", exist_ok=True)
    open(d + "/lib/y.dart", "w").write("import 'package:p0_0/x.dart' if (dart.library.io) 'package:p0_1/x.dart' as p;\nint y() => p.f(1);\n")
    open(d + "/m.dart", "w").write("import 'package:bad/y.dart';\nvoid main() => print(y());\n")
    open(d + "/BUILD.bazel", "w").write('load("@rules_dart//dart:defs.bzl", "dart_binary", "dart_library", "dart_test")\ndart_library(name = "bad", srcs = ["lib/y.dart"], deps = ["//l1/p1_0"])\ndart_test(name = "t", main = "m.dart", deps = [":bad"])\n[dart_binary(name = m, main = "m.dart", compile_mode = m, deps = [":bad"]) for m in ("exe", "kernel", "jit-snapshot")]\n')
P
for n in A B; do for t in t exe kernel jit-snapshot; do say "#### $n //bad:$t"; say '```'; (cd "$WS/$n" && $BZ build //bad:$t 2>&1 | grep -E "not a direct dep|^ERROR.*failed|Error in" | cut -c1-330 || true) | tee -a "$GITHUB_STEP_SUMMARY"; say '```'; done; (cd "$WS/$n" && $BZ shutdown); done
cd "$HEAD/rules_dart/e2e/layering_check"
x() { local want=$1; shift; if $BZ "$@" > "$OUT/e2e.log" 2>&1; then r=0; else r=1; fi; say "- e2e/layering_check: bazel $*: $([ $r = $want ] && echo as expected || echo WRONG)"; }
x 1 build //:user; x 1 build //:conditional; x 0 build --features=-dart_layering_check //:user; x 0 build //:user_ok //:facade_user //:conditional_ok; $BZ shutdown
cd "$HEAD/rules_dart"; timeout 900 $BZ test --disk_cache="$RUNNER_TEMP/dc" --keep_going //dart/tests:all > "$OUT/tests.log" 2>&1 || say "- tests exit $?"
grep -E "FAILED|TIMEOUT|Executed|ERROR" "$OUT/tests.log" | head -30 | tee -a "$GITHUB_STEP_SUMMARY"
