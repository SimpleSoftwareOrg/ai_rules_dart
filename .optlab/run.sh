#!/usr/bin/env bash
# E3: DartKernelInfo without closure_excluded and unseeded_base_kmods (v1). E4: v1, and the module worker keeps its package config in memory (v2).
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
tree v1 9be2f0e91; tree v2 415960cb7; V="$RUNNER_TEMP/v"
G="--layers 100 --fakes 300"
ws hubA "$BASE" $G; ws hubB "$V/v1" $G
for n in hubA hubB; do (cd "$WS/$n" && $BZ build --nobuild //... 2>&1 | tail -2); done
python3 "$AB" --name "E3 analysis, 2,000 libraries and 300 libraries that depend on package:test" --pairs 7 --a "$(analyze hubA)" --b "$(analyze hubB)"
for n in hubA hubB; do prof $n //... 12; (cd "$WS/$n"; $BZ shutdown; $BZ build --nobuild //... 2>&1 | tail -1); say "- heap after gc, fresh server, $n: $(heap $n)"; (cd "$WS/$n"; $BZ shutdown); done
G="--layers 50 --bin"; ws cfgA "$V/v1" $G; ws cfgB "$V/v2" $G
b() { echo "cd $WS/$1 && $BZ build --@rules_dart//dart:extra_dart_defines=N=\$RANDOM\$RANDOM //bin:kernel"; }
for n in cfgA cfgB; do (cd "$WS/$n" && $BZ build //bin:kernel 2>&1 | tail -3); cp -L "$WS/$n/bazel-bin/bin/kernel.dill" "$RUNNER_TEMP/$n.dill"
  (cd "$WS/$n"; say "- output of the modules, $n: $(find -L bazel-out/*/bin/l* -type f -printf '%s\n' | awk '{s+=$1;n++} END {printf "%.1f MB in %d files", s/1e6, n}'), package configs $(find -L bazel-out/*/bin/l* -name '*.package_config.json' -printf '%s\n' | awk '{s+=$1;n++} END {printf "%.1f MB in %d files", s/1e6, n}')"
   find -L bazel-out/*/bin/l* -type f ! -name '*.package_config.json' ! -name '*.params' | sort | xargs sha256sum > "$OUT/$n.sha"); done
cmp "$RUNNER_TEMP/cfgA.dill" "$RUNNER_TEMP/cfgB.dill" && say "- E4 //bin:kernel identical"; diff "$OUT/cfgA.sha" "$OUT/cfgB.sha" > "$OUT/sha.diff" && say "- E4 all $(wc -l < "$OUT/cfgA.sha") other module outputs identical" || { say "- E4 module outputs differ"; head -5 "$OUT/sha.diff"; }
python3 "$AB" --name "E4 all 1,000 modules recompiled, //bin:kernel" --pairs 5 --warmup 0 --a "$(b cfgA)" --b "$(b cfgB)"
for n in cfgA cfgB; do cpu "E4 all modules recompiled into an empty disk cache, $n" "$(b $n) --disk_cache=$RUNNER_TEMP/dc-$n"; say "- disk cache $n: $(du -sm "$RUNNER_TEMP/dc-$n" | cut -f1) MB"; rm -rf "$RUNNER_TEMP/dc-$n"; done
for n in cfgA cfgB; do (cd "$WS/$n" && $BZ shutdown); done
cd "$HEAD/rules_dart"; timeout 900 $BZ test --keep_going //dart/tests:all //dart/private/tools:package_config_test //dart/private/tools:module_compiler_test > "$OUT/tests.log" 2>&1 || say "- rules_dart tests exit $?"
grep -E "FAILED|TIMEOUT|Executed|ERROR" "$OUT/tests.log" | head -30 | tee -a "$GITHUB_STEP_SUMMARY"; $BZ shutdown
cd "$HEAD/rules_flutter"; timeout 600 $BZ test --keep_going //flutter/tests:unused_inputs_test //flutter/tests:kernel_target_modular_test //flutter/tests:custom_kernel_defines_test //flutter/tests:language_version_test > "$OUT/ftests.log" 2>&1 || say "- rules_flutter tests exit $?"
grep -E "FAILED|TIMEOUT|Executed|ERROR" "$OUT/ftests.log" | head -30 | tee -a "$GITHUB_STEP_SUMMARY"
