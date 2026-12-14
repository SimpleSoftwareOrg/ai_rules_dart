#!/usr/bin/env bash
# E10: dart_test without a configuration of its own.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
ws tsA "$BASE" --layers 50 --tests 100; ws tsB "$HEAD" --layers 50 --tests 100
ws bnA "$BASE" --layers 50 --tests 100 --bin; ws bnB "$HEAD" --layers 50 --tests 100 --bin
# Generated data of a test, also a target of //...
for n in tsA tsB; do mkdir -p "$WS/$n/gen"; printf 'genrule(name = "out", outs = ["out.txt"], cmd = "echo x > $@", visibility = ["//visibility:public"])\n' > "$WS/$n/gen/BUILD.bazel"
  (cd "$WS/$n"; f=$(grep -l dart_test\( l*/*/BUILD.bazel | head -1); sed -i 's#dart_test(#dart_test(data = ["//gen:out"], #' "$f"); done
for n in tsA tsB; do (cd "$WS/$n"; $BZ test //... > "$OUT/$n.test.log" 2>&1 || say "- $n tests exit $?"; grep -E "Executed|processes|FAILED|ERROR" "$OUT/$n.test.log" | sed "s/^/- $n: /" | head -8 | tee -a "$GITHUB_STEP_SUMMARY"
  say "- $n: $($BZ build --nobuild --define=c=1 //... 2>&1 | grep -E 'Analyzed')"; say "- $n: genrule actions $($BZ aquery 'mnemonic("Genrule", deps(//...))' 2>/dev/null | grep -c '^action')"); done
for k in ts bn; do python3 "$AB" --name "E10 analysis, 1,000 libraries and 100 tests, workspace $k" --pairs 12 --warmup 2 --a "$(analyze ${k}A)" --b "$(analyze ${k}B)"; done
for n in bnA bnB; do (cd "$WS/$n"; say "- $n: $($BZ build --nobuild --define=c=1 //... 2>&1 | grep -E 'Analyzed')"); done
for i in 1 2 3; do for n in tsA tsB bnA bnB; do fresh_heap $n; done; done
# The programs: a linked kernel, a linked exe, and a test, from both.
for n in bnA bnB; do (cd "$WS/$n"; $BZ build //bin:kernel //bin:exe 2>&1 | tail -3; cp -L bazel-bin/bin/kernel.dill "$RUNNER_TEMP/$n.dill"; cp -L bazel-bin/bin/exe "$RUNNER_TEMP/$n.exe" 2>/dev/null || ls -la bazel-bin/bin); done
cmp "$RUNNER_TEMP/bnA.dill" "$RUNNER_TEMP/bnB.dill" && say "- bin kernel identical" || say "- KERNEL DIFFERS"
cmp "$RUNNER_TEMP/bnA.exe" "$RUNNER_TEMP/bnB.exe" && say "- bin exe identical" || say "- EXE DIFFERS"
(cd "$WS/tsA"; find -L bazel-out/*/bin/l*/ -name 't*_test*.dill' | sed 's#^bazel-out/[^/]*/##' | sort -u | head -3); for n in tsA tsB; do (cd "$WS/$n"; find -L bazel-out/*/bin/l*/ -name '*_test*.dill' -not -path '*runfiles*' | while read -r f; do echo "$(sha256sum < "$f" | cut -c1-64) ${f#bazel-out/*/}"; done | sort -k2 > "$OUT/$n.dills"); done
diff "$OUT/tsA.dills" "$OUT/tsB.dills" > /dev/null && say "- $(wc -l < "$OUT/tsA.dills") test kernels identical" || say "- TEST KERNELS DIFFER $(wc -l < "$OUT/tsA.dills") $(wc -l < "$OUT/tsB.dills")"
for n in tsA tsB bnA bnB; do (cd "$WS/$n" && $BZ shutdown); done
cd "$HEAD/rules_dart"; timeout 900 $BZ test --keep_going //dart/tests:all //dart/tests/link_modules:all > "$OUT/tests.log" 2>&1 || say "- rules_dart tests exit $?"
grep -E "FAILED|TIMEOUT|Executed|ERROR" "$OUT/tests.log" | head -30 | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown
