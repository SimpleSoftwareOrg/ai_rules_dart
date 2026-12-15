#!/usr/bin/env bash
# L5 relopts: release options against stock, Flutter 3.47.7, e2e/stock_dev_loop (rel_ws.py adds a deferred library, a
# dart_defines target from lab.env + lab.json, and split_debug_info / obfuscate variants of the app).
# (1) Linux release: libapp.so, .symbols and obfuscation map of the rules (default, split_debug_info, obfuscate+split) against
#     `flutter build linux --release [--split-debug-info] [--obfuscate]`; gen_snapshot argv; `flutter symbolize` of the
#     rules' and stock's symbols on a trace the app prints; the cost of each option (edit -> bundle, gen_snapshot seconds).
# (2) --dart-define-from-file: the values the app reads (stock: the files on the command line; rules: dart_defines).
# (3) web: deferred library -> part files of stock and the rules (dart2js, dart2wasm), and whether Chromium fetches them lazily.
# Main's rules only ($BASE): nothing in the rules changes.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=900 SMOKE_LIMIT=420
export SHIMLOG="" F="$RUNNER_TEMP/flutter" PATH="$RUNNER_TEMP/flutter/bin:$PATH" W="$RUNNER_TEMP/ws" ST="$RUNNER_TEMP/stock"
export DISPLAY=:99 LIBGL_ALWAYS_SOFTWARE=1
. "$L/sections.sh"
say() { tee -a "$S"; }
VARS="default sdi obf"
lt() { case "$1" in default) echo app_linux ;; *) echo "app_linux_$1" ;; esac; }
at() { case "$1" in default) echo app_flutter ;; *) echo "app_flutter_$1" ;; esac; }
sflags() { case "$1" in default) ;; sdi) echo "--split-debug-info=$T/sym-sdi" ;; obf) echo "--obfuscate --split-debug-info=$T/sym-obf --extra-gen-snapshot-options=--save-obfuscation-map=$T/stock-obf-map.json" ;; esac; }
DEFS="--dart-define-from-file=lab.env --dart-define-from-file=lab.json"

check() {
  for f in loop_ws rel_ws webcmp logs dl sizes; do python3 -m py_compile "$L/$f.py"; done
  python3 "$L/loop_ws.py" "$W" "$BASE"; python3 "$L/rel_ws.py" "$W"
  cd "$W"; last 3 bazel build --nobuild -c opt //:app_linux //:app_linux_sdi //:app_linux_obf //:web //:web_js //:lab_defines
}
shim() { # each binary named logs "seconds<TAB>name<TAB>argv" to $SHIMLOG after it ends
  local b; for b; do
    [ -e "$b" ] || { echo "no $b"; continue; }
    mv "$b" "$b.real"
    printf '#!/bin/bash\ns=$(date +%%s.%%N); "%s.real" "$@"; rc=$?; e=$(date +%%s.%%N)\n[ -z "$SHIMLOG" ] || printf "%%s\\t%%s\\t%%s\\n" "$(awk "BEGIN{print $e-$s}")" "%s" "$*" >> "$SHIMLOG"; exit $rc\n' "$b" "$(basename "$b")" > "$b"
    chmod +x "$b"
  done
}
setup() {
  local t=$SECONDS
  (python3 -m pip install -q playwright > "$O/pw-install.log" 2>&1 && python3 -m playwright install --with-deps chromium >> "$O/pw-install.log" 2>&1; echo "rc=$?" >> "$O/pw-install.log") &
  sudo apt-get update -qq > /dev/null 2>&1 || true
  last 3 sudo apt-get install -y -qq xvfb clang cmake ninja-build pkg-config g++ libgtk-3-dev liblzma-dev libegl1 libgles2 libgl1-mesa-dri
  echo "apt: $((SECONDS - t)) s"; t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 3 flutter --version; last 3 flutter precache --linux --web; echo "Flutter: $((SECONDS - t)) s"
  shim "$F/bin/cache/dart-sdk/bin/dart" "$F/bin/cache/dart-sdk/bin/dartaotruntime" $(ls "$F"/bin/cache/artifacts/engine/linux-x64*/gen_snapshot)
  rm -rf "$ST"; mkdir -p "$ST"; (cd "$W" && tar --exclude='./bazel-*' -cf - .) | (cd "$ST" && tar xf -)
  cd "$ST"; last 3 flutter pub get
  wait; tail -3 "$O/pw-install.log"
}
bazel_builds() {
  cd "$W"; local t=$SECONDS v
  last 3 bazel build -c opt --profile="$O/first.json.gz" //:app_linux //:app_linux_sdi //:app_linux_obf //:web //:web_js //:lab_defines \
    //:app_flutter_sdi //:app_flutter_obf --output_groups=+debug_info,+obfuscation_map
  echo "bazel first -c opt build (3 Linux bundles, 2 web apps; fetches and tools from source): $((SECONDS - t)) s" | say
  python3 "$L/logs.py" "first -c opt build, actions by mnemonic" "$O/first.json.gz" | head -30
  mkdir -p "$T/out"
  for v in $VARS; do
    rm -rf "$T/out/bazel-$v"; cp -rL "$(bazel cquery -c opt --output=files "//:$(lt $v)" 2> /dev/null | head -1)" "$T/out/bazel-$v"
    bazel cquery -c opt --output=files --output_groups=debug_info,obfuscation_map "//:$(at $v)" 2> /dev/null | while read -r f; do cp "$f" "$T/out/bazel-$v.$(basename "$f")"; done
    bazel aquery -c opt "mnemonic(FlutterAotElf, //:$(at $v))" --output=jsonproto 2> /dev/null > "$O/aq-aot-$v.json"
  done
  for k in web web_js; do rm -rf "$T/out/bazel-$k"; cp -rL "$(bazel cquery -c opt --output=files "//:$k" 2> /dev/null | grep "_web$" | head -1)" "$T/out/bazel-$k"; done
  cp "$(bazel cquery -c opt --output=files //:lab_defines 2> /dev/null | head -1)" "$O/lab_defines.flagfile"
  echo "#### the rules' dart_defines output (lab.env + lab.json)"; cat -A "$O/lab_defines.flagfile"
  ls -la "$T/out"
}
stock_builds() {
  cd "$ST"; local v t k
  for v in $VARS; do
    rm -rf build/linux; t=$SECONDS
    export SHIMLOG="$T/shim-linux-$v.log"; last 3 flutter build linux --release $DEFS $(sflags $v); export SHIMLOG=""
    echo "stock flutter build linux --release $(sflags $v | sed "s#$T/##g"): $((SECONDS - t)) s" | say
    rm -rf "$T/out/stock-$v"; cp -r build/linux/x64/release/bundle "$T/out/stock-$v"
  done
  for k in web web_js; do
    rm -rf build/web; t=$SECONDS
    export SHIMLOG="$T/shim-$k.log"; last 3 flutter build web --release $([ $k = web ] && echo --wasm); export SHIMLOG=""
    echo "stock flutter build web $([ $k = web ] && echo --wasm): $((SECONDS - t)) s" | say
    rm -rf "$T/out/stock-$k"; cp -r build/web "$T/out/stock-$k"
  done
  cp "$T"/shim-*.log "$O/"; ls -la "$T"/sym-* "$T"/stock-obf-map.json || true
}
compare_linux() {
  python3 "$L/sizes.py" "$T" | say
  local v
  echo "#### gen_snapshot argv"
  for v in $VARS; do
    echo "stock $v: $(grep -P "\tgen_snapshot\t" "$T/shim-linux-$v.log" | cut -f1,3 | sed "s#$T/##g; s#$ST/##g" | cut -c1-900)"
    python3 -c "import json,sys; d=json.load(open(sys.argv[1])); [print('rules', sys.argv[2]+':', ' '.join(a['arguments'][1:])[:900]) for a in d.get('actions',[])]" "$O/aq-aot-$v.json" "$v"
  done
  echo "#### defines the stock kernel compile got (frontend_server argv) and the rules' flagfile"
  grep -P "\tdartaotruntime\t" "$T/shim-linux-default.log" | grep -o -- "-D[A-Z_]*=[^ ]*\( [^-][^ ]*\)*" | grep -E "^-D(E|J)_" | sort | tee "$T/stock-defs.txt" || true
  sort "$O/lab_defines.flagfile" > "$T/rules-defs.txt"; echo "rules:"; cat "$T/rules-defs.txt"
  echo "#### diff (stock argv split on spaces is approximate; the app output below is authoritative)"; diff "$T/stock-defs.txt" "$T/rules-defs.txt" || true
}
run_apps() {
  (Xvfb :99 -screen 0 1280x1024x24 > /dev/null 2>&1 &); sleep 2
  local v x d
  for d in $(cd "$T/out" && ls -d bazel-default bazel-sdi bazel-obf stock-default stock-sdi stock-obf); do
    x=$(find "$T/out/$d" -maxdepth 1 -type f -executable | head -1)
    rm -f "$T/run-$d.txt"; (cd "$T/out/$d" && RDF_OUT="$T/run-$d.txt" timeout 10 "$x" > "$T/run-$d.log" 2>&1 || true)
    echo "== $d ($(basename "$x")):"; cat "$T/run-$d.txt" 2> /dev/null | cut -c1-600 || { echo "no RDF_OUT file; stdout:"; tail -20 "$T/run-$d.log"; }
  done
  echo "#### rdf-defines per bundle" | say
  for d in bazel-default stock-default; do echo "$d: $(grep rdf-defines "$T/run-$d.txt" 2> /dev/null)" | say; done
  python3 - "$T/run-bazel-default.txt" "$T/run-stock-default.txt" <<'Q' | say
import json, sys
def load(p):
    for l in open(p):
        if l.startswith("rdf-defines "): return json.loads(l[len("rdf-defines "):])
    return {}
a, b = load(sys.argv[1]), load(sys.argv[2])
print("| key | rules | stock | same |\n|---|---|---|---|")
for k in sorted(set(a) | set(b)): print(f"| {k} | `{a.get(k)}` | `{b.get(k)}` | {'yes' if a.get(k) == b.get(k) else '**NO**'} |")
Q
}
symbolize() {
  local d s
  for d in sdi obf; do
    for s in bazel stock; do
      sed -n '/^rdf-trace-begin/,/^rdf-trace-end/p' "$T/run-$s-$d.txt" | sed '1d;$d' > "$T/trace-$s-$d.txt" || true
      echo "== $s $d trace:"; head -8 "$T/trace-$s-$d.txt"
      if [ $s = bazel ]; then sym="$T/out/bazel-$d.$(at $d).symbols"; else sym=$(ls "$T"/sym-$d/*.symbols | head -1); fi
      echo "-- flutter symbolize -d $(basename "$sym"):"; flutter symbolize -d "$sym" -i "$T/trace-$s-$d.txt" 2>&1 | head -8 || true
    done
  done
  echo "#### obfuscation maps: entries, sample"; for f in "$T/out/bazel-obf.$(at obf).obfuscation_map.json" "$T/stock-obf-map.json"; do python3 -c "import json,sys; m=json.load(open(sys.argv[1])); print(sys.argv[1].split('/')[-1], len(m), m[:6])" "$f" || true; done
}
web() {
  local k
  for k in web web_js; do
    python3 "$L/webcmp.py" "$k: stock flutter build web$([ $k = web ] && echo ' --wasm') against the rules' //:$k (-c opt)" "$T/out/stock-$k" "$T/out/bazel-$k" | tee "$O/cmp-$k.md" | head -40
    echo "program files: stock: $(cd "$T/out/stock-$k" && ls main.dart* *.part.js 2> /dev/null | tr '\n' ' ')" | say
    echo "program files: rules: $(cd "$T/out/bazel-$k" && ls main.dart* *.part.js 2> /dev/null | tr '\n' ' ')" | say
    (cd "$T/out" && for f in $(cd "stock-$k" && ls *.part.js 2> /dev/null); do cmp "stock-$k/$f" "bazel-$k/$f" && echo "$f identical"; done) | say || true
  done
  python3 "$L/dl.py" stock-js="$T/out/stock-web_js" rules-js="$T/out/bazel-web_js" stock-wasm="$T/out/stock-web" rules-wasm="$T/out/bazel-web" | tee "$O/dl.txt" | grep "^|" | say
}
edit_main() { python3 - "$1/lib/main.dart" "$2" <<'Q'
import re, sys
p, n = sys.argv[1:3]; s = open(p).read(); t = re.sub(r"labOut\('rdf-mark start[^']*'\)", f"labOut('rdf-mark start {n}')", s, count=1)
assert t != s; open(p, "w").write(t)
Q
}
cost() { # after an edit of main.dart: each variant's edit -> bundle (own kernel + gen_snapshot), rotating order
  local r v t order
  cd "$W"
  for r in 1 2 3; do
    edit_main "$W" "r$r"
    case $r in 1) order="default sdi obf" ;; 2) order="sdi obf default" ;; 3) order="obf default sdi" ;; 4) order="default obf sdi" ;; esac
    for v in $order; do
      t=$(date +%s.%N); bazel build -c opt --profile="$O/cost-$v-$r.json.gz" "//:$(lt $v)" > "$T/b.log" 2>&1 || { tail -50 "$T/b.log"; return 1; }
      t=$(awk "BEGIN{printf \"%.2f\", $(date +%s.%N)-$t}")
      python3 - "$O/cost-$v-$r.json.gz" "$v" "$r" "$t" <<'Q' | say
import gzip, json, sys
p, v, r, t = sys.argv[1:5]; d = {}
for e in json.load(gzip.open(p))["traceEvents"]:
    if e.get("ph") == "X" and e.get("cat") == "action processing":
        m = e.get("args", {}).get("mnemonic") or e["name"].split()[0]; d[m] = d.get(m, 0) + e["dur"] / 1e6
print(f"| rules | {v} | round {r} | wall {t} s | aot {d.get('FlutterAotElf', 0):.2f} s | kernel {d.get('FlutterKernelCompile', 0):.2f} s |")
Q
    done
  done
  cd "$ST"
  for r in 1 2; do
    edit_main "$ST" "s$r"
    case $r in 1) order="default sdi obf" ;; 2) order="obf sdi default" ;; esac
    for v in $order; do
      export SHIMLOG="$T/shim-cost-$v-$r.log"; t=$(date +%s.%N)
      flutter build linux --release $DEFS $(sflags $v) > "$T/b.log" 2>&1 || { tail -50 "$T/b.log"; return 1; }
      t=$(awk "BEGIN{printf \"%.2f\", $(date +%s.%N)-$t}"); export SHIMLOG=""
      echo "| stock | $v | round $r | wall $t s | gen_snapshot $(grep -P "\tgen_snapshot\t" "$T/shim-cost-$v-$r.log" | cut -f1 | head -1) s | frontend $(grep -P "\tdartaotruntime\t" "$T/shim-cost-$v-$r.log" | grep -c frontend_server || true) runs |" | say
    done
  done
}
smoke check
section setup setup
section bazel bazel_builds
section stock stock_builds setup
section linux compare_linux bazel stock
section apps run_apps bazel stock
section symbolize symbolize apps
section web web bazel stock
section cost cost bazel stock
(cd "$W" && bazel shutdown) || true
finish
