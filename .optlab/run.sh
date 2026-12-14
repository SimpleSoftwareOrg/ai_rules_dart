#!/usr/bin/env bash
# E7: a dart_library without a build hook has no edge to the ten platform constraints, the Android API flag and (a named one) the link tool.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
G="--layers 150"
ws impA "$BASE" $G; ws impB "$HEAD" $G
for n in impA impB; do (cd "$WS/$n" && $BZ build --nobuild //... 2>&1 | tail -2); done
python3 "$AB" --name "E7 analysis, 3,000 libraries of one file" --pairs 15 --warmup 2 --a "$(analyze impA)" --b "$(analyze impB)"
for i in 1 2 3; do for n in impA impB; do (cd "$WS/$n"; $BZ shutdown; $BZ build --nobuild //... 2>&1 | tail -1); say "- heap after gc, fresh server $i, $n: $(heap $n)"; (cd "$WS/$n"; $BZ shutdown); done; done
for n in impA impB; do (cd "$WS/$n"; $BZ build --nobuild //... >/dev/null 2>&1; say "- deps of one library, $n: $($BZ cquery --implicit_deps 'deps(//l0/p0_0, 1)' 2>/dev/null | wc -l)"; $BZ shutdown); done
for e in build_hooks link_hook; do (cd "$HEAD/rules_dart/e2e/$e"; $BZ test --keep_going //... > "$OUT/e2e-$e.log" 2>&1; r=$?; say "- e2e/$e: exit $r, $(grep -E '^Executed' "$OUT/e2e-$e.log" | tail -1)"; $BZ shutdown) || { say "- e2e/$e failed"; tail -20 "$OUT/e2e-$e.log"; }; done
cd "$HEAD/rules_dart"; timeout 900 $BZ test --keep_going //dart/tests:all > "$OUT/tests.log" 2>&1 || say "- rules_dart tests exit $?"
grep -E "FAILED|TIMEOUT|Executed|ERROR" "$OUT/tests.log" | head -30 | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown
cd "$HEAD/rules_flutter"; timeout 700 $BZ test --keep_going //flutter/tests:native_assets_test //flutter/tests:validation_test //flutter/tests:flutter_pub_scc_test > "$OUT/ftests.log" 2>&1 || say "- rules_flutter tests exit $?"
grep -E "FAILED|TIMEOUT|Executed|ERROR" "$OUT/ftests.log" | head -30 | tee -a "$GITHUB_STEP_SUMMARY"
