#!/usr/bin/env bash
# L5 wasm-hashes (eighth agent). (1) Every release web bundle hashes the web SDK's CanvasKit .wasm files again (stock
# WebTemplatedFiles' wasmHashes, ~0.35 s per release web edit, run 49483206006). B: one FlutterCanvasKitHashes action per
# toolchain writes those entries; the bundle's templated files run with a web SDK without canvaskit/ and get the entries put in
# front. A = main, B = this branch. Bundles of both lines (3.47.7, 3.50.1) compared byte for byte; 12 alternating asset edits
# of the dart2js app (only FlutterWebBundle runs); web_test, action_inputs_test, the e2e bundle tests on B.
# (2) The Linux runner executable: e2e/linux_example's flutter-create runner, -c opt, as the rules link it (and stripped),
# against stock `flutter build linux --release` of a fresh `flutter create` app: sections, linking, symbols.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=900 SMOKE_LIMIT=360
. "$L/sections.sh"
say() { tee -a "$S"; }
TG="//:lab_js //:app_wasm //:app_js //:app_no_pwa"
check() {
  python3 -m py_compile "$L/wex_ws.py" "$L/wex50_ws.py"; bash -n "$L/run.sh"
  python3 "$L/wex_ws.py" "$T/ws_A" "$BASE"; python3 "$L/wex_ws.py" "$T/ws_B" "$HEAD"
  python3 "$L/wex50_ws.py" "$T/ws50_A" "$BASE" 3.50.1 > /dev/null; python3 "$L/wex50_ws.py" "$T/ws50_B" "$HEAD" 3.50.1 > /dev/null
  cd "$T/ws_B"; last 2 bazel build --nobuild -c opt $TG
}
build() {
  local s t w
  for w in ws ws50; do
    for s in A B; do
      cd "$T/${w}_$s"; bazel build -c opt $([ $w = ws ] && echo $TG || echo //:lab_js //:app_wasm) > "$T/first-$w$s.log" 2>&1 || { tail -80 "$T/first-$w$s.log"; return 1; }
      rm -rf "$T/out-$w$s"; mkdir -p "$T/out-$w$s"
      for t in lab_js app_wasm app_js app_no_pwa; do if [ -d "bazel-bin/${t}_web" ]; then cp -rL "bazel-bin/${t}_web" "$T/out-$w$s/$t"; fi; done
      grep -h "Hashing the CanvasKit\|FlutterCanvasKitHashes" "$T/first-$w$s.log" | head -2 || true
      bazel shutdown
    done
    echo "$w: files that differ between A and B: $(diff -rq "$T/out-${w}A" "$T/out-${w}B" | wc -l) of $(find "$T/out-${w}A" -type f | wc -l)" | say
    { diff -rq "$T/out-${w}A" "$T/out-${w}B" || true; } | sed "s#$T/##g" | head | say
    { grep -o '"wasmHashes":{[^}]*}' "$T/out-${w}B/app_wasm/flutter_bootstrap.js" || echo "no wasmHashes"; } | cut -c1-400 | say
  done
  cd "$T/ws_B"; echo "FlutterCanvasKitHashes actions under lab_js + app_wasm: $(bazel aquery -c opt 'mnemonic("FlutterCanvasKitHashes", deps(//:lab_js + //:app_wasm))' --output=text 2> /dev/null | grep -c 'Mnemonic: FlutterCanvasKitHashes' || true)" | say
  bazel shutdown
}
edits() {
  local i s a b
  echo "| edit | side | wall s | FlutterWebBundle s |" | say; echo "|---|---|---|---|" | say
  for i in $(seq 1 12); do
    for s in $([ $((i % 2)) = 1 ] && echo A B || echo B A); do
      cd "$T/ws_$s"; echo "asset edit $i" > assets/message.txt
      a=$(date +%s.%N); bazel build -c opt --profile="$O/e$i$s.json.gz" //:lab_js > "$T/e$i$s.log" 2>&1 || { tail -80 "$T/e$i$s.log"; return 1; }; b=$(date +%s.%N)
      python3 - "$O/e$i$s.json.gz" "$i" "$s" "$(echo "$b - $a" | bc)" <<'Q' | tee -a "$O/edits.tsv" | awk -F'\t' '{printf "| %s | %s | %.2f | %.3f |\n", $1, $2, $3, $4}' | say
import gzip, json, sys
prof, i, s, wall = sys.argv[1:]
ev = json.load(gzip.open(prof)); ev = ev["traceEvents"] if isinstance(ev, dict) else ev
wb = sum(e.get("dur", 0) for e in ev if "Writing the web bundle" in str(e.get("name", ""))) / 1e6
print(f"{i}\t{s}\t{wall}\t{wb}")
Q
    done
  done
  for s in A B; do (cd "$T/ws_$s" && bazel shutdown); done
  python3 - "$O/edits.tsv" <<'Q' | say
import statistics as st, sys
rows = [l.split("\t") for l in open(sys.argv[1]).read().split("\n") if l]
for k, name in ((3, "FlutterWebBundle s"), (2, "wall s")):
    a = {r[0]: float(r[k]) for r in rows if r[1] == "A"}; b = {r[0]: float(r[k]) for r in rows if r[1] == "B"}
    pairs = [(a[i], b[i]) for i in a if i in b]; wins = sum(1 for x, y in pairs if y < x)
    def q(v): v = sorted(v); n = len(v); return f"{st.median(v):.3f} (IQR {v[n // 4]:.3f}-{v[(3 * n) // 4]:.3f})"
    print(f"- {name}: A {q([x for x, _ in pairs])}, B {q([y for _, y in pairs])}, B faster in {wins}/{len(pairs)} pairs, median diff {st.median([y - x for x, y in pairs]):+.3f}")
Q
}
tests() {
  cd "$T/ws_B"; last 20 bazel test -c opt //:verify_deterministic_bundle_test //:verify_service_worker_test //:verify_index_html_test --test_output=errors; bazel shutdown
  cd "$HEAD/rules_flutter"; last 20 bazel test //flutter/tests:web_test //flutter/tests:action_inputs_test --test_output=errors; bazel shutdown
}
LX="$T/lx"
linux_rules() {
  rm -rf "$LX"; cp -r "$BASE/rules_flutter/e2e/linux_example" "$LX"; rm -f "$LX/MODULE.bazel.lock"
  sed -i "s#path = \"../..\"#path = \"$BASE/rules_flutter\"#; s#path = \"../../../rules_dart\"#path = \"$BASE/rules_dart\"#" "$LX/MODULE.bazel"
  printf '\ncommon --lockfile_mode=off\nbuild --disk_cache=\n' >> "$LX/.bazelrc"
  cd "$LX"; mkdir -p "$T/runner"
  last 3 bazel build -c opt //:__app_runner
  cp -L "$(bazel cquery -c opt --output=files //:__app_runner 2> /dev/null | head -1)" "$T/runner/rules-opt"
  { bazel aquery -c opt 'mnemonic("CppLink", //:__app_runner)' --output=text 2> /dev/null || true; } | tr ' ' '\n' | grep -E "^-(l|Wl|static|pie|no-pie|fuse|s$|O)|\.a$|libc\+\+|stdlib|^-B" | sort | uniq -c | head -40 > "$O/rules-link-flags.txt" || true
  last 2 bazel build -c opt --strip=always //:__app_runner
  cp -L "$(bazel cquery -c opt --strip=always --output=files //:__app_runner 2> /dev/null | head -1)" "$T/runner/rules-opt-strip"
  bazel shutdown
}
linux_stock() {
  local F="$T/flutter347"
  sudo apt-get install -y -qq ninja-build libgtk-3-dev > "$O/apt.log" 2>&1 || { tail -30 "$O/apt.log"; return 1; }
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  export PATH="$F/bin:$PATH"; flutter config --no-analytics > /dev/null 2>&1 || true
  cd "$T"; rm -rf stockapp; last 2 flutter create --platforms=linux --project-name linux_example stockapp
  if cmp -s "$LX/linux/runner/my_application.cc" stockapp/linux/runner/my_application.cc; then echo "runner sources: my_application.cc same as linux_example's" | say; else echo "runner sources: my_application.cc differs from linux_example's" | say; fi
  cd stockapp; flutter build linux --release -v > "$O/stock-linux.log" 2>&1 || { tail -60 "$O/stock-linux.log"; return 1; }
  cp build/linux/x64/release/bundle/linux_example "$T/runner/stock-release"
  { grep -E "my_application.cc" "$O/stock-linux.log" || true; } | head -3 | cut -c1-600
  { grep -h "CMAKE_CXX_COMPILER:\|CMAKE_BUILD_TYPE:\|CMAKE_CXX_FLAGS_RELEASE:" build/linux/x64/release/CMakeCache.txt || true; } | head -4
}
linux_cmp() {
  local f
  cd "$T/runner"; echo "#### Linux runner executables" | say
  for f in *; do
    echo "- $f: $(stat -c %s "$f") B, $(file -b "$f" | cut -d, -f1-2), NEEDED: $(readelf -d "$f" | grep NEEDED | grep -oE '\[[^]]+\]' | tr -d '[]' | tr '\n' ' ')" | say
    echo "  - sections over 2 KB: $(size -A "$f" | awk '$2 > 2000 {printf "%s %s, ", $1, $2}')" | say
    echo "  - .symtab entries: $(nm "$f" 2> /dev/null | wc -l); defined C++ runtime symbols (std::__1, __cxa, _Unwind, __cxxabi): $(nm -C --defined-only "$f" 2> /dev/null | grep -cE 'std::__1|__cxa|_Unwind|__cxxabi' || true); .debug sections: $(readelf -S "$f" | grep -c '\.debug' || true)" | say
    nm -C --size-sort -S --defined-only "$f" 2> /dev/null | tail -12 | awk '{ $1=""; print }' | sed 's/^/      /' > "$O/top-$f.txt" || true
  done
  for f in *; do echo "top symbols of $f:"; cat "$O/top-$f.txt"; done
  echo "rules link flags (CppLink):"; cat "$O/rules-link-flags.txt"
}
smoke check
section build build
section edits edits build
section tests tests build
section linux_rules linux_rules
section linux_stock linux_stock linux_rules
section linux_cmp linux_cmp linux_rules
finish
