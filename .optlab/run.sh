#!/usr/bin/env bash
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
T="$RUNNER_TEMP"; OUT="$GITHUB_WORKSPACE/optlab-out"; L="python3 $HEAD/.optlab/logs.py"
for v in a b; do
  repo="$BASE"; [ $v = b ] && repo="$HEAD"
  python3 "$HEAD/.optlab/gen.py" "$T/ws_$v" "$repo" --packages 24 --files 5
  python3 - "$T/ws_$v/app/BUILD.bazel" <<'P'
import sys, re
p = sys.argv[1]; s = open(p).read(); i = s.index('flutter_web_bundle(\n    name = "web"'); w = s[i:]
s += w.replace('name = "web"', 'name = "web_js",\n    compiler = "dart2js"', 1) + w.replace('name = "web"', 'name = "web_maps",\n    compiler = "dart2js",\n    source_maps = True', 1)
open(p, "w").write(s)
P
  cd "$T/ws_$v"
  bazel build -c opt //app:web //app:web_js //app:web_maps --profile="$OUT/first_$v.profile.gz" --noslim_profile 2>&1 | tail -15
  $L "three web apps, $v" "$OUT/first_$v.profile.gz"
done
same() { echo "== $1"; diff -rq "$T/ws_a/bazel-bin/app/$1" "$T/ws_b/bazel-bin/app/$1" && echo "$1: identical, $(find -L "$T/ws_b/bazel-bin/app/$1" -type f | wc -l) files" | tee -a "$GITHUB_STEP_SUMMARY"; }
bad=0; for d in web_web web_js_web web_maps_web; do same $d || bad=1; done
if [ $bad = 1 ]; then
  for d in web_web web_js_web; do ls -l "$T"/ws_{a,b}/bazel-bin/app/$d/main.dart.js; cmp "$T"/ws_{a,b}/bazel-bin/app/$d/main.dart.js || true
    diff <(tr ';{}' '\n\n\n' < "$T/ws_a/bazel-bin/app/$d/main.dart.js") <(tr ';{}' '\n\n\n' < "$T/ws_b/bazel-bin/app/$d/main.dart.js") | head -40 || true; done
fi
ed() { echo "f=$T/ws_$1/packages/pkg23/lib/src/f0.dart; echo \"// \$(date +%s%N)\" >> \$f; sed -i \"s/var t = [0-9]*;/var t = \$((RANDOM + 2));/\" \$f"; }
busy="\$(awk '/^cpu /{print \$2+\$3+\$4}' /proc/stat)" # machine CPU ticks (1/100 s), Bazel's actions included
cpu() { echo "c=$busy; $2; echo $1 \$(($busy - c)) >> $OUT/cpu.txt"; }
for v in a b; do f="$T/ws_$v/bazel-bin/app/web_found_icons.json"; [ -f "$f" ] && { echo "found icons: $(head -c 300 "$f")"; }; done
cd "$GITHUB_WORKSPACE"
python3 "$AB" --name web_js_release_edit --pairs 10 --warmup 0 --prep-a "$(ed a)" --prep-b "$(ed b)" \
  --a "$(cpu js_a "cd $T/ws_a && bazel build -c opt //app:web_js")" --b "$(cpu js_b "cd $T/ws_b && bazel build -c opt //app:web_js")"
python3 "$AB" --name web_wasm_release_edit --pairs 8 --warmup 0 --prep-a "$(ed a)" --prep-b "$(ed b)" \
  --a "$(cpu wasm_a "cd $T/ws_a && bazel build -c opt //app:web --profile=$T/pa.gz --noslim_profile && cp $T/pa.gz $OUT/wasm_a_\$(date +%s).profile.gz")" \
  --b "$(cpu wasm_b "cd $T/ws_b && bazel build -c opt //app:web --profile=$T/pb.gz --noslim_profile && cp $T/pb.gz $OUT/wasm_b_\$(date +%s).profile.gz")"
echo "machine CPU ticks per build (1/100 s)" | tee -a "$GITHUB_STEP_SUMMARY"; sort "$OUT/cpu.txt" | tee -a "$GITHUB_STEP_SUMMARY"
for f in "$OUT"/wasm_*; do $L "$(basename "$f")" "$f" | grep "###\|Dart2\|WebBundle\|FindIcons"; done
(cd "$T/ws_a" && bazel shutdown); (cd "$T/ws_b" && bazel shutdown)
cd "$HEAD/rules_flutter"
bazel test --output_groups=-dart_analyze,-dart_format //flutter/tests:web_test //flutter/tests:action_inputs_test //flutter/private/tools:web_template_test //flutter/private/tools:web_guard_test --keep_going 2>&1 | tail -60
