#!/usr/bin/env bash
# L5 boot350: which program a browser loads from the 3.50.1 WASM bundles (stock's flutter_bootstrap.js has a `_flutter.supportsDart2Wasm` line
# the rules' lacks); below, the web350 header.
# L5 web350: release web output on Flutter 3.50.1 (icons from the compilers' recorded uses, not const_finder): stock `flutter build
# web` and `--wasm` against the rules' -c opt build of e2e/web_example (wex50_ws.py: 3.50.1 toolchain, lock pins of other_line). A =
# main's rules (JS and WASM), B = the wasm-opt fix of this branch (WASM). Files and parts, compile commands, icon fonts, times.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=900 SMOKE_LIMIT=420
export SHIMLOG="" F="$RUNNER_TEMP/flutter" PATH="$RUNNER_TEMP/flutter/bin:$PATH" V=3.50.1
. "$L/sections.sh"
say() { tee -a "$S"; }
WA="$T/ws_A"; WB="$T/ws_B"; ST="$T/stock"
check() {
  for f in wex_ws wex50_ws webcmp cmds logs; do python3 -m py_compile "$L/$f.py"; done
  python3 "$L/wex50_ws.py" "$WA" "$BASE" $V > /dev/null; python3 "$L/wex50_ws.py" "$WB" "$HEAD" $V > /dev/null
  cd "$WA"; last 2 bazel build --nobuild -c opt //:lab_js //:app_wasm
}
shim() {
  local b; for b; do
    [ -e "$b" ] || { echo "no $b"; continue; }
    mv "$b" "$b.real"
    printf '#!/bin/bash\ns=$(date +%%s.%%N); "%s.real" "$@"; rc=$?; e=$(date +%%s.%%N)\n[ -z "$SHIMLOG" ] || printf "%%s\\t%%s\\t%%s\\n" "$(awk "BEGIN{print $e-$s}")" "%s" "$*" >> "$SHIMLOG"; exit $rc\n' "$b" "$(basename "$b")" > "$b"
    chmod +x "$b"
  done
}
setup() {
  local t=$SECONDS
  git clone -q --depth 1 -b $V https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 3 flutter --version; last 3 flutter precache --web; echo "Flutter: $((SECONDS - t)) s"
  shim "$F/bin/cache/dart-sdk/bin/dart" "$F/bin/cache/dart-sdk/bin/dartaotruntime" "$F/bin/cache/dart-sdk/bin/utils/wasm-opt" \
    "$F/bin/cache/artifacts/engine/linux-x64/font-subset"
  rm -rf "$ST"; mkdir -p "$ST"; (cd "$WA" && tar --exclude='./bazel-*' -cf - .) | (cd "$ST" && tar xf -)
  cd "$ST"; last 3 flutter pub get
}
stock() {
  local k t; cd "$ST"
  for k in wasm; do
    rm -rf build/web .dart_tool/flutter_build; t=$SECONDS
    export SHIMLOG="$T/shim-$k.log"; last 3 flutter build web --release $([ $k = wasm ] && echo --wasm); export SHIMLOG=""
    echo "stock $V flutter build web $([ $k = wasm ] && echo --wasm) (nothing cached): $((SECONDS - t)) s" | say
    rm -rf "$T/out/stock-$k"; mkdir -p "$T/out"; cp -r build/web "$T/out/stock-$k"; cut -f1,2 "$T/shim-$k.log" | tr '\n' ' '; echo
  done
  cp "$T"/shim-*.log "$O/"
}
bz() {
  local s k t tgt out
  for s in A B; do
    cd "$T/ws_$s"; t=$SECONDS
    last 3 bazel build -c opt --profile="$O/$s.json.gz" //:app_wasm
    echo "bazel $V $s first -c opt build: $((SECONDS - t)) s" | say
    python3 "$L/logs.py" "$V $s: first -c opt build" "$O/$s.json.gz" | grep -E "^\| Flutter|^critical" | head -12
    for k in wasm; do
      tgt=$([ $k = js ] && echo lab_js || echo app_wasm)
      bazel aquery -c opt "mnemonic(\"FlutterDart2JS|FlutterDart2Wasm|FlutterDart2JSCFE|FlutterWebBundle\", //:$tgt)" --include_param_files --output=jsonproto > "$O/aq-$s-$k.json" 2> /dev/null
      out=$(bazel cquery -c opt --output=files "//:$tgt" 2> /dev/null | grep "_web$" | head -1)
      rm -rf "$T/out/$s-$k"; cp -rL "$out" "$T/out/$s-$k"
    done
  done
}
boot() {
  for f in A-wasm B-wasm stock-wasm; do grep -o "_flutter.supportsDart2Wasm[^;]*;" "$T/out/$f/flutter_bootstrap.js" | cut -c1-200 | sed "s/^/$f: /" || echo "$f: no supportsDart2Wasm line"; done | say
  BOOT_WINDOW=1 python3 "$L/boot2.py" stock-3.50.1-wasm "$T/out/stock-wasm" main-3.50.1-wasm "$T/out/A-wasm" fix-3.50.1-wasm "$T/out/B-wasm"
}
compare() {
  python3 "$L/webcmp.py" "$V js: stock flutter build web against main's //:lab_js" "$T/out/stock-js" "$T/out/A-js" | say
  python3 "$L/cmds.py" "$V js: compile commands" "$T/shim-js.log" "$O/aq-A-js.json" | grep -v "^- " | say
  python3 "$L/webcmp.py" "$V wasm: stock flutter build web --wasm against main's //:app_wasm" "$T/out/stock-wasm" "$T/out/A-wasm" | grep -v "| yes |$" | say
  python3 "$L/webcmp.py" "$V wasm: stock flutter build web --wasm against the fix's //:app_wasm" "$T/out/stock-wasm" "$T/out/B-wasm" | grep -v "| yes |$" | say
  python3 "$L/cmds.py" "$V wasm: compile commands (main)" "$T/shim-wasm.log" "$O/aq-A-wasm.json" | cut -c1-1500
  python3 "$L/cmds.py" "$V wasm: compile commands (fix)" "$T/shim-wasm.log" "$O/aq-B-wasm.json" | grep -v "^- " | say
  echo "#### icon fonts"; find "$T/out" -name "*.otf" | sort | xargs ls -l | awk '{print $5, $9}' | sed "s#$T/out/##" | say
}
smoke check
section setup setup
section stock stock setup
section bazel bz
section boot boot stock bazel
for s in A B; do (cd "$T/ws_$s" && bazel shutdown) || true; done
finish
