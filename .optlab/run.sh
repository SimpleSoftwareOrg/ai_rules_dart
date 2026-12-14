#!/usr/bin/env bash
# swiftpm_pin of e2e/ios_plugin_matrix (11 SwiftPM plugins). A = plugin manifests one after another, B = through the pool the packages use.
set -euo pipefail
W="$RUNNER_TEMP/w"; mkdir -p "$W"; OUT="$GITHUB_WORKSPACE/optlab-out"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(swift --version 2>/dev/null | head -1)"
git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$W/flutter"; export PATH="$W/flutter/bin:$PATH"
flutter config --no-analytics --enable-swift-package-manager > "$W/f.log" 2>&1 || { tail -30 "$W/f.log"; exit 1; }
for s in "$BASE a" "$HEAD b"; do set -- $s
  (cd "$1/rules_flutter/e2e/ios_plugin_matrix" && { flutter pub get > "$W/get.log" 2>&1 || { tail -40 "$W/get.log"; exit 1; }; }
   bazel --output_base="$RUNNER_TEMP/ob-$2" run --repository_cache="$RUNNER_TEMP/rc" --script_path="$W/pin-$2" //:swiftpm_pin > "$W/build.log" 2>&1 || { tail -40 "$W/build.log"; exit 1; })
done
pin() { echo "$W/pin-$1 --cache-dir $W/c$1 --out optlab_model.json"; }
plain() { echo "find $W/c$1/eval -name '*.json' -exec grep -l '^{\"dump\"' {} + | xargs rm"; }
for s in a b; do t0=$(date +%s); $(pin $s) 2>&1 | tail -5 | tee -a "$GITHUB_STEP_SUMMARY"; say "first run $s: $(( $(date +%s) - t0 )) s (a also fills SwiftPM's own cache: not comparable)"; done
M=rules_flutter/e2e/ios_plugin_matrix/optlab_model.json; cmp "$BASE/$M" "$HEAD/$M"; say "models byte-identical: $(stat -f %z "$HEAD/$M") bytes"
say "plugin evaluations in the cache: $(grep -l '^{"dump"' "$W"/ca/eval/*.json | wc -l), packages: $(grep -L '^{"dump"' "$W"/ca/eval/*.json | wc -l); scratch of the plugins $(du -sm "$W/ca/scratch/plugins" | cut -f1) MB"
echo "nothing stale: $( { time $(pin a) >/dev/null 2>&1; } 2>&1 | grep real)" | tee -a "$GITHUB_STEP_SUMMARY"
python3 "$AB" --name "11 plugin manifests stale, checkouts kept" --pairs 6 --prep-a "$(plain a)" --a "$(pin a)" --prep-b "$(plain b)" --b "$(pin b)"
python3 "$AB" --name "everything stale, checkouts kept" --pairs 5 --warmup 0 --prep-a "rm $W/ca/eval/*.json" --a "$(pin a)" --prep-b "rm $W/cb/eval/*.json" --b "$(pin b)"
python3 "$AB" --name "plugin manifests stale, plugin checkouts gone, SwiftPM cache filled" --pairs 5 --warmup 0 --prep-a "$(plain a); rm -rf $W/ca/scratch/plugins" --a "$(pin a)" --prep-b "$(plain b); rm -rf $W/cb/scratch/plugins" --b "$(pin b)"
cmp "$BASE/$M" "$HEAD/$M"; say "models still byte-identical"
cd "$HEAD/rules_flutter"; bazel test --output_groups=-dart_analyze,-dart_format --test_output=errors $(bazel query 'tests(//tools/swiftpm_pin/...) + tests(//tests/swiftpm_pin/...)' 2>/dev/null) 2>&1 | tee "$OUT/test.log" | tail -15
say "$(grep -E '^Executed|FAILED' "$OUT/test.log" | tr '\n' ';')"
