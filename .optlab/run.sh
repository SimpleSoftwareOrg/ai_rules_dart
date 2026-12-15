#!/usr/bin/env bash
# L5 browsers350 (eighth agent): Flutter 3.50.1, web_example with an app that prints one `rdf-mark` line (its program and the
# values of the stock tool's reserved defines). (1) Release JS and WASM bundles of stock `flutter build web [--wasm]` and of
# main's rules (//:lab_js, //:app_wasm), plus the rules' WASM bundle with stock's `_flutter.supportsDart2Wasm` line added, in
# headless Chromium, Firefox and WebKit (Playwright): boots? which program and renderer, which files? (2) The reserved defines:
# the same mark from `flutter test` against `bazel test`, the compile commands' -D flags (stock shims, rules aquery), a
# native flutter_application's compile actions.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=900 SMOKE_LIMIT=300
export SHIMLOG="" F="$RUNNER_TEMP/flutter" PATH="$RUNNER_TEMP/flutter/bin:$PATH" V=3.50.1
. "$L/sections.sh"
say() { tee -a "$S"; }
W="$T/ws"; ST="$T/stock"
check() {
  for f in wex_ws ws350 pw webcmp aqd expr; do python3 -m py_compile "$L/$f.py"; done
  bash -n "$L/run.sh"
  python3 "$L/ws350.py" "$W" "$BASE" | tail -5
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
  (python3 -m pip install -q playwright > "$O/pw-install.log" 2>&1 && python3 -m playwright install --with-deps chromium firefox webkit >> "$O/pw-install.log" 2>&1; echo "rc=$?" >> "$O/pw-install.log") &
  git clone -q --depth 1 -b $V https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 3 flutter --version; last 3 flutter precache --web; echo "Flutter: $((SECONDS - t)) s"
  cd "$W"; last 5 flutter pub get; { grep -A4 "^  flutter_test:" pubspec.lock || echo "no flutter_test in the lock"; }; rm -rf .dart_tool .flutter-plugins-dependencies
  shim "$F/bin/cache/dart-sdk/bin/dart" "$F/bin/cache/dart-sdk/bin/dartaotruntime"
  rm -rf "$ST"; mkdir -p "$ST"; (cd "$W" && tar --exclude='./bazel-*' -cf - .) | (cd "$ST" && tar xf -)
  cd "$ST"; last 3 flutter pub get
  wait; tail -3 "$O/pw-install.log"; grep -q "rc=0" "$O/pw-install.log"; echo "setup: $((SECONDS - t)) s"
}
stock() {
  local k t; cd "$ST"; mkdir -p "$T/out"
  for k in js wasm; do
    rm -rf build/web .dart_tool/flutter_build; t=$SECONDS
    export SHIMLOG="$T/shim-$k.log"; last 3 flutter build web --release $([ $k = wasm ] && echo --wasm); export SHIMLOG=""
    echo "stock $V flutter build web $([ $k = wasm ] && echo --wasm): $((SECONDS - t)) s"
    rm -rf "$T/out/stock-$k"; cp -r build/web "$T/out/stock-$k"
    ls build/*.support.js build/web/*.support.js 2> /dev/null || true
  done
  export SHIMLOG="$T/shim-test.log"; flutter test test/version_test.dart -r expanded > "$O/stock-test.txt" 2>&1 || { tail -50 "$O/stock-test.txt"; exit 1; }; export SHIMLOG=""
  echo "#### stock flutter test: mark" | say; { grep -o "rdf-mark.*" "$O/stock-test.txt" || echo "(no mark)"; } | head -1 | sed 's/^/    /' | say
  cp "$T"/shim-*.log "$O/"
  echo "#### stock: reserved defines on its compile commands (shim logs)" | say
  for k in js wasm test; do
    echo "- $k: $(grep -oE -- "(-D|--define=)(FLUTTER|flutter)[A-Za-z_.]*=[^ ]*" "$T/shim-$k.log" | sort -u | tr '\n' ' ')" | say
    awk -F'\t' '{print $1, $2, substr($3, 1, 220)}' "$T/shim-$k.log" | head -12
  done
}
bz() {
  local k t tgt out
  cd "$W"; t=$SECONDS
  last 3 bazel build -c opt //:lab_js //:app_wasm
  echo "bazel first -c opt build of both: $((SECONDS - t)) s"
  for k in js wasm; do
    tgt=$([ $k = js ] && echo lab_js || echo app_wasm)
    out=$(bazel cquery -c opt --output=files "//:$tgt" 2> /dev/null | grep "_web$" | head -1)
    rm -rf "$T/out/rules-$k"; cp -rL "$out" "$T/out/rules-$k"; chmod -R u+w "$T/out/rules-$k"
    bazel aquery -c opt "mnemonic(\"FlutterDart2JS|FlutterDart2Wasm|FlutterDart2JSCFE\", //:$tgt)" --include_param_files --output=text > "$O/aq-$k.txt" 2> /dev/null
  done
  echo "#### rules: -D flags on the web compiles (aquery, -c opt)" | say
  for k in js wasm; do echo "- $k:" | say; python3 "$L/aqd.py" "$O/aq-$k.txt" | say; done
  bazel test //:version_test --test_output=all > "$O/rules-test.txt" 2>&1 || { tail -60 "$O/rules-test.txt"; echo "bazel test FAILED" | say; }
  echo "#### rules bazel test: mark" | say; { grep -o "rdf-mark.*" "$O/rules-test.txt" || echo "(no mark)"; } | head -1 | sed 's/^/    /' | say
  for m in fastbuild opt; do
    bazel aquery -c $m "deps(//:lab_native)" --include_param_files --output=text > "$O/aq-native-$m.txt" 2> "$O/aq-native-err.txt" || { tail -30 "$O/aq-native-err.txt"; continue; }
    echo "- native flutter_application, -c $m, -D flags per mnemonic:" | say; python3 "$L/aqd.py" "$O/aq-native-$m.txt" | say
  done
  bazel shutdown
}
boot() {
  echo "#### supportsDart2Wasm line in flutter_bootstrap.js" | say
  for f in stock-js stock-wasm rules-js rules-wasm; do echo "- $f: $(grep -o "_flutter.supportsDart2Wasm[^;]*;" "$T/out/$f/flutter_bootstrap.js" | cut -c1-90 || echo none)"; done | say
  local line; line=$(grep -o "_flutter.supportsDart2Wasm = [^;]*;" "$T/out/stock-wasm/flutter_bootstrap.js" | head -1)
  echo "stock line: $line"; [ -n "$line" ]
  python3 "$L/expr.py" "$T/out/stock-wasm/flutter.js" "$T/out/stock-wasm/flutter_bootstrap.js" | say
  rm -rf "$T/out/rulesline-wasm"; cp -r "$T/out/rules-wasm" "$T/out/rulesline-wasm"
  python3 - "$T/out/rulesline-wasm/flutter_bootstrap.js" "$line" <<'EOF'
import sys; p, line = sys.argv[1:3]; s = open(p).read(); i = s.index("_flutter.buildConfig = "); j = s.index("\n", i) + 1
open(p, "w").write(s[:j] + line + "\n" + s[j:]); print("line added after buildConfig")
EOF
  python3 "$L/pw.py" "$O/shots" stock-js="$T/out/stock-js" rules-js="$T/out/rules-js" stock-wasm="$T/out/stock-wasm" rules-wasm="$T/out/rules-wasm" rulesline-wasm="$T/out/rulesline-wasm"
}
compare() {
  python3 "$L/webcmp.py" "$V js: stock against rules //:lab_js" "$T/out/stock-js" "$T/out/rules-js" | grep -v "| yes |$" | head -40 | say
  python3 "$L/webcmp.py" "$V wasm: stock against rules //:app_wasm" "$T/out/stock-wasm" "$T/out/rules-wasm" | grep -v "| yes |$" | head -40 | say
  for k in js wasm; do echo "- version.json $k: stock $(cat "$T/out/stock-$k/version.json" 2> /dev/null) rules $(cat "$T/out/rules-$k/version.json" 2> /dev/null)"; done | say
}
smoke check
section setup setup
section stock stock setup
section bazel bz setup
section boot boot stock bazel
section compare compare stock bazel
finish
