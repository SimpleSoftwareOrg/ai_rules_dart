#!/usr/bin/env bash
# E5: DartKernelInfo.owned and .edges hold one entry per library (Label, tuple of Files) in place of one pair of strings per source and edge.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
G="--layers 50 --files 60"
ws ownA "$BASE" $G; ws ownB "$HEAD" $G
for n in ownA ownB; do (cd "$WS/$n" && $BZ build --nobuild //... 2>&1 | tail -2); done
python3 "$AB" --name "E5 analysis, 1,000 libraries of 60 files" --pairs 10 --a "$(analyze ownA)" --b "$(analyze ownB)"
for i in 1 2 3; do for n in ownA ownB; do (cd "$WS/$n"; $BZ shutdown; $BZ build --nobuild //... 2>&1 | tail -1); say "- heap after gc, fresh server $i, $n: $(heap $n)"; (cd "$WS/$n"; $BZ shutdown); done; done
for n in ownA ownB; do prof $n //... 14; (cd "$WS/$n"; $BZ shutdown); done
cd "$HEAD/rules_dart"; timeout 900 $BZ test --keep_going //dart/tests:all > "$OUT/tests.log" 2>&1 || say "- rules_dart tests exit $?"
grep -E "FAILED|TIMEOUT|Executed|ERROR" "$OUT/tests.log" | head -30 | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown
cd "$HEAD/rules_flutter"; timeout 700 $BZ test --keep_going //flutter/tests:scc_module_test //flutter/tests:kernel_target_modular_test //tests/rules_testing:all > "$OUT/ftests.log" 2>&1 || say "- rules_flutter tests exit $?"
grep -E "FAILED|TIMEOUT|Executed|ERROR" "$OUT/ftests.log" | head -30 | tee -a "$GITHUB_STEP_SUMMARY"
