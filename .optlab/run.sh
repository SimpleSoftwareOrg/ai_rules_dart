#!/usr/bin/env bash
# The web debug edit loop: today's dart2wasm debug build against dart2js (-O1, -O0) on the same edits, and three ways of
# the dev compiler (DDC) run on the same inputs outside Bazel (whole program, modular, incremental frontend_server), each
# assembled into a static bundle and booted in headless Chrome. Main's rules only ($BASE): nothing in the rules changes.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" SECTION_LIMIT=900 SMOKE_LIMIT=300
. "$L/sections.sh"
check() {
  for f in webab ddc boot loop_ws; do python3 -m py_compile "$L/$f.py"; done
  python3 "$L/loop_ws.py" "$T/web" "$BASE"
  cd "$T/web"; last 2 bazel build --nobuild -c dbg //:web //:web_js //:web_js0
}
build() {
  cd "$T/web"; s=$SECONDS
  last 3 bazel build -c dbg //:web //:web_js //:web_js0
  echo "first build of the three debug web apps: $((SECONDS - s)) s" | tee -a "$S"
  ls -la bazel-bin/ | grep -E "web" | head -40
}
ddc() { python3 "$L/ddc.py" "$T/web" "$T/ddc" 2; }
boot() {
  cd "$T/web"; last 2 bazel build -c dbg //:web //:web_js
  python3 "$L/boot.py" wasm-debug "$T/web/bazel-bin/web_web" dart2js-debug "$T/web/bazel-bin/web_js_web" \
    ddc-fes "$T/ddc/bundle_fes" ddc-modular "$T/ddc/bundle_modular" ddc-whole "$T/ddc/bundle_whole"
}
webab() { python3 "$L/webab.py" "$T/web" 2 web web_js web_js0; }
smoke check
section build build
section ddc ddc build
section boot boot build
section webab webab build
cd "$T/web" && bazel shutdown || true
finish
