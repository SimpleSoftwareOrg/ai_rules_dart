#!/usr/bin/env bash
# L5 bundle-phases: where the ~2.4 s of `FlutterWebBundle` go on a release web edit (the action is on the critical path after the
# compilers). The asset tool prints a timestamp per phase of its `web` command to stderr (lab instrumentation only). Flutter 3.47.7,
# e2e/web_example: lab_js (dart2js) and app_wasm, first build, then 4 release edits of the JS app.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=900 SMOKE_LIMIT=300
. "$L/sections.sh"
say() { tee -a "$S"; }
W="$T/ws"
check() { python3 -m py_compile "$L/wex_ws.py"; python3 "$L/wex_ws.py" "$W" "$HEAD"; cd "$W"; last 2 bazel build --nobuild -c opt //:lab_js //:app_wasm; }
phases() { grep -E "INFO: From Writing the web bundle|optlab-phase" "$1" | sed 's/^/  /'; }
edit_app() { python3 - "$1" "$2" <<'Q'
import re, sys
p, n = sys.argv[1] + "/lib/main.dart", sys.argv[2]; s = open(p).read()
t = re.sub(r"tooltip: 'Increment[^']*'", f"tooltip: 'Increment {n}'", s); assert t != s; open(p, "w").write(t)
Q
}
first() {
  cd "$W"; bazel build -c opt --profile="$O/first.json.gz" //:lab_js //:app_wasm > "$T/first.log" 2>&1 || { tail -100 "$T/first.log"; return 1; }
  phases "$T/first.log" | say
  python3 "$L/logs.py" "first -c opt build" "$O/first.json.gz" | grep -E "^\| FlutterWebBundle"
}
edits() {
  local i; cd "$W"
  for i in 1 2 3 4; do
    edit_app "$W" "e$i"; bazel build -c opt --profile="$O/e$i.json.gz" //:lab_js > "$T/e$i.log" 2>&1 || { tail -100 "$T/e$i.log"; return 1; }
    echo "edit $i:" | say; phases "$T/e$i.log" | say
    GITHUB_STEP_SUMMARY=/dev/null python3 "$L/logs.py" "edit $i" "$O/e$i.json.gz" | grep -E "^\| Flutter|^critical" | say
  done
  find "bazel-bin/lab_js_web" -type f | wc -l; du -sb bazel-bin/lab_js_web
}
smoke check
section first first
section edits edits first
(cd "$W" && bazel shutdown) || true
finish
