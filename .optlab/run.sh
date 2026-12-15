#!/usr/bin/env bash
# The web debug edit loop: today's dart2wasm debug build against dart2js (-O1, -O0) on the same edits, and three ways of
# the dev compiler (DDC) run on the same inputs outside Bazel (whole program, modular, incremental frontend_server), each
# assembled into a static bundle and booted in headless Chrome. Main's rules only ($BASE): nothing in the rules changes.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" SECTION_LIMIT=900 SMOKE_LIMIT=300
. "$L/sections.sh"
check() {
  for f in webab ddc boot loop_ws it_ws; do python3 -m py_compile "$L/$f.py"; done
  python3 "$L/loop_ws.py" "$T/web" "$BASE"
  cd "$T/web"; last 2 bazel build --nobuild -c dbg //:web //:web_js //:web_js0
}
build() {
  cd "$T/web"; s=$SECONDS
  last 3 bazel build -c dbg //:web //:web_js
  echo "first build of the three debug web apps: $((SECONDS - s)) s" | tee -a "$S"
  ls -la bazel-bin/ | grep -E "web" | head -40
}
ddc() { python3 "$L/ddc.py" "$T/web" "$T/ddc" 2; }
boot() {
  cd "$T/web"; last 2 bazel build -c dbg //:web //:web_js
  python3 "$L/boot.py" wasm-debug "$T/web/bazel-bin/web_web" dart2js-debug "$T/web/bazel-bin/web_js_web" \
    ddc-fes "$T/ddc/bundle_fes" ddc-modular "$T/ddc/bundle_modular" ddc-whole "$T/ddc/bundle_whole"
}
itedit() { echo "// edit $RANDOM$RANDOM" >> "$1/integration_test/app_test.dart"; }
export -f itedit
itest() { # a web integration test's edit loop: `bazel test` compiles it in release under the default -c fastbuild
  local v; for v in rel dbg; do python3 "$L/it_ws.py" "$T/it_$v" "$BASE" $([ $v = dbg ] && echo dbg); done
  for v in rel dbg; do cd "$T/it_$v"; last 3 bazel test //:app_test --test_output=errors; grep -E -m3 "Dart2Wasm|-O[0-9]" bazel-testlogs/app_test/test.log || true; done
  for v in rel dbg; do (cd "$T/it_$v" && bazel aquery 'mnemonic("FlutterDart2Wasm|FlutterDart2JS", //:app_test)' --output=text 2> /dev/null | grep -oE "Mnemonic: \w+|-O[0-9]|--(no-)?minify|enable-asserts" | sort | uniq -c | tr '\n' ' '; echo " <- $v") | tee -a "$S"; done
  python3 "$AB" --name web_integration_test_after_an_edit_fastbuild_vs_dbg --pairs 6 --warmup 1 --prep-a "itedit $T/it_rel" --prep-b "itedit $T/it_dbg" \
    --a "cd $T/it_rel && bazel test //:app_test" --b "cd $T/it_dbg && bazel test //:app_test"
  for v in rel dbg; do (cd "$T/it_$v" && bazel shutdown); done
}
webab() { python3 "$L/webab.py" "$T/web" 2 web web_js web_js0; }
smoke check
section build build
section ddc ddc build
section boot boot build
section itest itest
cd "$T/web" && bazel shutdown || true
finish
