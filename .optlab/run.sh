#!/usr/bin/env bash
# E9: a module's package config holds its own and its direct dependencies' packages, not the closure's.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
G="--layers 50 --bin"; ws drA "$BASE" $G; ws drB "$HEAD" $G
for n in drA drB; do (cd "$WS/$n" && $BZ build //bin:kernel 2>&1 | tail -3); cp -L "$WS/$n/bazel-bin/bin/kernel.dill" "$RUNNER_TEMP/$n.dill"
  (cd "$WS/$n"; say "- $n: package configs $(find -L bazel-out/*/bin/l* -name '*.package_config.json' -printf '%s\n' | awk '{s+=$1;n++} END {printf "%d files, %.2f MB", n, s/1e6}')"
   find -L bazel-out/*/bin/l* -type f \( -path '*.kmod/*' -o -name '*.koutline' -o -path '*.klib/*' \) | sort | xargs sha256sum > "$OUT/$n.sha"); done
cmp "$RUNNER_TEMP/drA.dill" "$RUNNER_TEMP/drB.dill" && say "- bin kernel identical" || say "- KERNEL DIFFERS"
diff "$OUT/drA.sha" "$OUT/drB.sha" > /dev/null && say "- all $(wc -l < "$OUT/drA.sha") module, outline and digest files identical" || say "- MODULES DIFFER"
b() { echo "cd $WS/$1 && $BZ build --@rules_dart//dart:extra_dart_defines=N=\$RANDOM\$RANDOM //bin:kernel"; }
python3 "$AB" --name "E9 all 1,000 modules recompiled, bin kernel" --pairs 6 --warmup 1 --a "$(b drA)" --b "$(b drB)"
for n in drA drB; do cpu "E9 all modules recompiled, $n" "$(b $n)"; done
python3 "$AB" --name "E9 analysis, 1,000 libraries of one file" --pairs 15 --warmup 2 --a "$(analyze drA)" --b "$(analyze drB)"
for i in 1 2 3; do fresh_heap drA; fresh_heap drB; done
cd "$HEAD/rules_dart/e2e/layering_check"
$BZ build //:user > "$OUT/lay1.log" 2>&1 && say "- layering: user built, WRONG" || say "- layering: $(grep -c "package 'leaf' is not a direct dependency of //:user" "$OUT/lay1.log") expected messages for user"
$BZ build //:conditional > "$OUT/lay2.log" 2>&1 && say "- layering: conditional built, WRONG" || say "- layering: $(grep -c "package 'leaf' is not a direct dependency of //:conditional" "$OUT/lay2.log") expected messages for conditional"
$BZ build --features=-dart_layering_check //:user > "$OUT/lay3.log" 2>&1 && say "- layering off: ok" || say "- layering off: FAILED"
$BZ build //:user_ok //:facade_user //:conditional_ok > "$OUT/lay4.log" 2>&1 && say "- layering direct/facade: ok" || say "- layering direct/facade: FAILED"
tail -n 15 "$OUT/lay1.log"; $BZ shutdown
cd "$HEAD/rules_dart"; timeout 900 $BZ test --keep_going //dart/tests:all > "$OUT/tests.log" 2>&1 || say "- rules_dart tests exit $?"
grep -E "FAILED|TIMEOUT|Executed|ERROR" "$OUT/tests.log" | head -30 | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown
