#!/usr/bin/env bash
# E11: DartImportCheck as a persistent worker.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
# Side measurement: the whole SDK archive a source build of the module compiler downloads, against what it keeps.
( cd "$RUNNER_TEMP"; v=3.14.2; s=$(date +%s.%N); curl -sL -o sdk.tgz "https://github.com/dart-lang/sdk/archive/refs/tags/$v.tar.gz"; m=$(date +%s.%N); mkdir sdkx; tar xzf sdk.tgz -C sdkx; e=$(date +%s.%N)
  k="sdk-$v/pkg/_fe_analyzer_shared/lib sdk-$v/pkg/build_integration/lib sdk-$v/pkg/front_end/lib sdk-$v/pkg/kernel/lib sdk-$v/pkg/vm/lib"; tar czf slim.tgz -C sdkx $k
  say "- SDK source archive $v: $(stat -c %s sdk.tgz) B, $(tar tzf sdk.tgz | wc -l) entries, download $(echo "$m - $s" | bc) s, unpack $(echo "$e - $m" | bc) s; the five lib/ directories alone: $(stat -c %s slim.tgz) B, $(tar tzf slim.tgz | wc -l) entries"; rm -rf sdkx sdk.tgz slim.tgz ) || say "- archive measurement failed"
ws icA "$BASE" --layers 50; ws icB "$HEAD" --layers 50
for n in icA icB; do (cd "$WS/$n"; $BZ build //... 2>&1 | tail -3); done
touchall() { echo "for f in $WS/$1/l*/*/lib/x.dart; do echo \"// \$RANDOM\$RANDOM\" >> \$f; done"; }
python3 "$AB" --name "E11 1,000 libraries edited, build of all targets" --pairs 8 --warmup 1 --prep-a "$(touchall icA)" --prep-b "$(touchall icB)" --a "cd $WS/icA && $BZ build //..." --b "cd $WS/icB && $BZ build //..."
for n in icA icB; do bash -c "$(touchall $n)"; cpu "E11 1,000 libraries edited, $n" "cd $WS/$n && $BZ build //..."; (cd "$WS/$n"; bash -c "$(touchall $n)"; say "- $n: $($BZ build //... 2>&1 | grep processes)"); done
one() { echo "echo \"// \$RANDOM\$RANDOM\" >> $WS/$1/l0/p0_0/lib/x.dart"; }
python3 "$AB" --name "E11 one library edited, build of all targets" --pairs 12 --warmup 2 --prep-a "$(one icA)" --prep-b "$(one icB)" --a "cd $WS/icA && $BZ build //..." --b "cd $WS/icB && $BZ build //..."
python3 "$AB" --name "E11 cold server, one library edited, build of all targets" --pairs 6 --warmup 1 --prep-a "$(one icA); cd $WS/icA; $BZ shutdown" --prep-b "$(one icB); cd $WS/icB; $BZ shutdown" --a "cd $WS/icA && $BZ build //..." --b "cd $WS/icB && $BZ build //..."
for n in icA icB; do (cd "$WS/$n" && $BZ shutdown); done
cd "$HEAD/rules_dart/e2e/layering_check"
for t in user conditional; do $BZ build //:$t > "$OUT/lay-$t.log" 2>&1 && say "- layering: $t built, WRONG" || say "- layering: $(grep -c "package 'leaf' is not a direct dependency of //:$t" "$OUT/lay-$t.log") expected messages for $t"; done
grep -A3 "DartImportCheck\|not a direct" "$OUT/lay-user.log" | head -12
$BZ build //:user_ok //:facade_user //:conditional_ok > "$OUT/lay4.log" 2>&1 && say "- layering direct/facade: ok" || say "- layering direct/facade: FAILED"; $BZ shutdown
cd "$HEAD/rules_dart"; timeout 900 $BZ test --keep_going //dart/tests:all //dart/private/tools:import_check_test //dart/private/tools:link_check_test //dart/tests/import_check_export:all > "$OUT/tests.log" 2>&1 || say "- rules_dart tests exit $?"
grep -E "FAILED|TIMEOUT|Executed|ERROR" "$OUT/tests.log" | head -30 | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown
