#!/usr/bin/env bash
# E8: one name shard in place of 16 for a module of fewer than 16 sources.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
G="--layers 50 --bin"; ws shA "$BASE" $G; ws shB "$HEAD" $G
for n in shA shB; do (cd "$WS/$n" && $BZ build //bin:kernel 2>&1 | tail -3); cp -L "$WS/$n/bazel-bin/bin/kernel.dill" "$RUNNER_TEMP/$n.dill"
  (cd "$WS/$n"; say "- library digest files, $n: $(find -L bazel-out/*/bin/l* -path '*.klib/*' -type f | wc -l), unused_inputs $(find -L bazel-out/*/bin/l* -name '*.unused_inputs' -printf '%s\n' | awk '{s+=$1} END {printf "%.1f MB", s/1e6}')"
   find -L bazel-out/*/bin/l* -type f \( -path '*.kmod/*' -o -path '*.koutline/*' \) | sort | xargs sha256sum > "$OUT/$n.sha"); done
cmp "$RUNNER_TEMP/shA.dill" "$RUNNER_TEMP/shB.dill" && say "- bin kernel identical"; diff "$OUT/shA.sha" "$OUT/shB.sha" > /dev/null && say "- all $(wc -l < "$OUT/shA.sha") module and outline files identical" || say "- MODULES DIFFER"
b() { echo "cd $WS/$1 && $BZ build --@rules_dart//dart:extra_dart_defines=N=\$RANDOM\$RANDOM //bin:kernel"; }
python3 "$AB" --name "E8 all 1,000 modules recompiled, bin kernel" --pairs 6 --warmup 1 --a "$(b shA)" --b "$(b shB)"
for n in shA shB; do cpu "E8 all modules recompiled, $n" "$(b $n)"; done
for n in shA shB; do cpu "E8 all modules recompiled into an empty disk cache, $n" "$(b $n) --disk_cache=$RUNNER_TEMP/dc-$n"; say "- disk cache $n: $(du -sm "$RUNNER_TEMP/dc-$n" | cut -f1) MB, $(find "$RUNNER_TEMP/dc-$n" -type f | wc -l) files"; done
python3 "$AB" --name "E8 analysis, 1,000 libraries of one file" --pairs 15 --warmup 2 --a "$(analyze shA)" --b "$(analyze shB)"
for n in shA shB; do (cd "$WS/$n" && $BZ build //bin:kernel 2>&1 | tail -1); done
e() { echo "printf '\n${2}\n' \$RANDOM\$RANDOM >> $WS/$1/l0/p0_0/lib/x.dart"; }
for k in "body int _b%s() => 1;" "API int api%s() => 1;"; do set -- $k; t=$1; shift
  python3 "$AB" --name "E8 $t edit of a leaf, bin kernel" --pairs 12 --warmup 2 --prep-a "$(e shA "$*")" --prep-b "$(e shB "$*")" --a "cd $WS/shA && $BZ build //bin:kernel" --b "cd $WS/shB && $BZ build //bin:kernel"
  for n in shA shB; do bash -c "$(e $n "$*")"; (cd "$WS/$n"; say "- $t edit, $n: $($BZ build //bin:kernel 2>&1 | grep processes)"); done; done
for i in 1 2; do fresh_heap shA; fresh_heap shB; done
cd "$HEAD/rules_dart"; timeout 900 $BZ test --keep_going //dart/tests:all > "$OUT/tests.log" 2>&1 || say "- rules_dart tests exit $?"
grep -E "FAILED|TIMEOUT|Executed|ERROR" "$OUT/tests.log" | head -30 | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown
