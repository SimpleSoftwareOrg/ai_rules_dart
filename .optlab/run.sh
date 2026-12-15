#!/usr/bin/env bash
# L5 wasm-combo: do #367 (dart2js fallback from the icon kernel) and #374 (const_finder beside the compilers) still shorten a release
# WASM edit once #845 runs wasm-opt? A = main + #845 (commit e48780026), B = A + the #367 and #374 diffs. Flutter 3.47.7, the larger
# app (e2e/stock_dev_loop + web), release edit of a string, alternating pairs; outputs compared; the covering tests on B.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=900 SMOKE_LIMIT=300
. "$L/sections.sh"
say() { tee -a "$S"; }
RA="$T/rules_a"; WA="$T/ws_A"; WB="$T/ws_B"
check() {
  for f in loop_ws logs; do python3 -m py_compile "$L/$f.py"; done
  [ -d "$RA" ] || git -C "$HEAD" worktree add --detach "$RA" e48780026 > /dev/null
  python3 "$L/loop_ws.py" "$WA" "$RA"; python3 "$L/loop_ws.py" "$WB" "$HEAD"
  cd "$WA"; last 2 bazel build --nobuild -c opt //:web; cd "$WB"; last 2 bazel build --nobuild -c opt //:web
}
build() {
  local s out
  for s in A B; do
    cd "$T/ws_$s"; last 3 bazel build -c opt --profile="$O/first-$s.json.gz" //:web
    out=$(bazel cquery -c opt --output=files //:web 2> /dev/null | grep "_web$" | head -1); rm -rf "$T/out-$s"; cp -rL "$out" "$T/out-$s"
  done
  diff -r "$T/out-A" "$T/out-B" && echo "A and B bundles byte-identical ($(find "$T/out-A" -type f | wc -l) files)" | say
}
edit_app() { python3 - "$1" "$2" <<'Q'
import re, sys
p, n = sys.argv[1] + "/lib/main.dart", sys.argv[2]; s = open(p).read()
t = re.sub(r"Text\('temp[0-9]*: ", f"Text('temp{n}: ", s); assert t != s; open(p, "w").write(t)
Q
}
export -f edit_app
timing() {
  python3 "$AB" --name loop_release_wasm_edit_845_vs_845_367_374 --pairs 6 --warmup 0 \
    --prep-a "edit_app $WA \$RANDOM" --prep-b "edit_app $WB \$RANDOM" \
    --a "cd $WA && bazel build -c opt //:web" --b "cd $WB && bazel build -c opt //:web"
  local s; for s in A B; do
    edit_app "$T/ws_$s" 777; cd "$T/ws_$s"; last 1 bazel build -c opt --profile="$O/edit-$s.json.gz" //:web
    python3 "$L/logs.py" "$s: one release edit" "$O/edit-$s.json.gz" | grep -E "^\| (Flutter|Dart)|^critical"
  done
}
tests() {
  cd "$HEAD/rules_flutter"
  last 30 bazel test //flutter/tests:web_test //flutter/tests:action_inputs_test //flutter/private/tools:web_template_test //flutter/private/tools:web_guard_test --test_output=errors
  bazel shutdown
}
smoke check
section build build
section timing timing build
section tests tests
for s in A B; do (cd "$T/ws_$s" && bazel shutdown) || true; done
finish
