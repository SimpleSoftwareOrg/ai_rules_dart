#!/usr/bin/env bash
# L5 pin-hash: the asset tool pins the service worker version with a sha256 of the whole web bundle, CanvasKit (38 MB, copied
# from the SDK) included: 0.5 s of the 2.5 s `FlutterWebBundle` on every release web edit (run 49483206006). B pins the version
# before the built-in assets are copied (they are the SDK's, named by the engine revision and the wasmHashes in the bootstrap).
# A = commit 6106dda57 (main + phase timestamps), B = A + the reorder. Flutter 3.47.7, e2e/web_example; outputs compared; 5
# alternating release edits of the dart2js app; the e2e determinism and service worker tests and web_test on B.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=900 SMOKE_LIMIT=300
. "$L/sections.sh"
say() { tee -a "$S"; }
RA="$T/rules_a"; WA="$T/ws_A"; WB="$T/ws_B"; TG="//:lab_js //:app_wasm //:app_js //:app_js_twin //:app_no_pwa"
check() {
  python3 -m py_compile "$L/wex_ws.py"
  [ -d "$RA" ] || git -C "$HEAD" worktree add --detach "$RA" 6106dda57 > /dev/null
  python3 "$L/wex_ws.py" "$WA" "$RA"; python3 "$L/wex_ws.py" "$WB" "$HEAD"
  cd "$WA"; last 2 bazel build --nobuild -c opt $TG; cd "$WB"; last 2 bazel build --nobuild -c opt $TG
}
build() {
  local s t
  for s in A B; do
    cd "$T/ws_$s"; bazel build -c opt $TG > "$T/first-$s.log" 2>&1 || { tail -80 "$T/first-$s.log"; return 1; }
    rm -rf "$T/out-$s"; mkdir -p "$T/out-$s"
    for t in lab_js app_wasm app_js app_no_pwa; do cp -rL "bazel-bin/${t}_web" "$T/out-$s/$t"; done
    echo "$s pin-sw-version per bundle (ms from the phase before):" | say
    grep -E "INFO: From Writing the web bundle|optlab-phase (templated|built-in-assets|pin-sw-version) " "$T/first-$s.log" | sed 's/^/  /' | say
  done
  echo "files that differ between A and B:" | say
  diff -rq "$T/out-A" "$T/out-B" | sed "s#$T/##g" | say || true
  for t in lab_js app_wasm app_js app_no_pwa; do
    grep -ho 'serviceWorkerVersion[^,]*' "$T/out-A/$t/flutter_bootstrap.js" "$T/out-B/$t/flutter_bootstrap.js" | cut -c1-60 | sed "s/^/  $t: /" | say || echo "  $t: no version" | say
  done
  diff -r -I serviceWorkerVersion "$T/out-A" "$T/out-B" > /dev/null && echo "A and B the same but the version lines ($(find "$T/out-A" -type f | wc -l) files)" | say
}
edit_app() { python3 - "$1" "$2" <<'Q'
import re, sys
p, n = sys.argv[1] + "/lib/main.dart", sys.argv[2]; s = open(p).read()
t = re.sub(r"tooltip: 'Increment[^']*'", f"tooltip: 'Increment {n}'", s); assert t != s; open(p, "w").write(t)
Q
}
edits() {
  local i s a b
  echo "| edit | side | wall s | FlutterWebBundle s | pin phase ms | built-in assets ms |" | say; echo "|---|---|---|---|---|---|" | say
  for i in 1 2 3 4 5; do
    for s in $([ $((i % 2)) = 1 ] && echo A B || echo B A); do
      cd "$T/ws_$s"; edit_app "$T/ws_$s" "e$i"
      a=$(date +%s.%N); bazel build -c opt --profile="$O/e$i$s.json.gz" //:lab_js > "$T/e$i$s.log" 2>&1 || { tail -80 "$T/e$i$s.log"; return 1; }; b=$(date +%s.%N)
      python3 - "$T/e$i$s.log" "$O/e$i$s.json.gz" "$i" "$s" "$(echo "$b - $a" | bc)" <<'Q' | say
import gzip, json, re, sys
log, prof, i, s, wall = sys.argv[1:]
ph = {m.group(1): int(m.group(2)) for m in re.finditer(r"optlab-phase (\S+) (\d+)", open(log).read())}
order = sorted(ph, key=ph.get); d = {k: ph[k] - ph[order[j - 1]] for j, k in enumerate(order) if j}
ev = json.load(gzip.open(prof)); ev = ev["traceEvents"] if isinstance(ev, dict) else ev
wb = sum(e.get("dur", 0) for e in ev if "Writing the web bundle" in str(e.get("name", ""))) / 1e6
print(f"| {i} | {s} | {float(wall):.2f} | {wb:.2f} | {d.get('pin-sw-version', '-')} | {d.get('built-in-assets', '-')} |")
Q
    done
  done
}
tests() {
  cd "$WB"; last 20 bazel test -c opt //:verify_deterministic_bundle_test //:verify_service_worker_test --test_output=errors; bazel shutdown
  cd "$HEAD/rules_flutter"; last 20 bazel test //flutter/tests:web_test --test_output=errors; bazel shutdown
}
smoke check
section build build
section edits edits build
section tests tests
for s in A B; do (cd "$T/ws_$s" && bazel shutdown) || true; done
finish
