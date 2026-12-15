#!/usr/bin/env bash
# L5 web-parity: release web output of the rules against stock `flutter build web` (JS) and `flutter build web --wasm`,
# Flutter 3.47.7 (the rules' default line), for e2e/web_example and the larger e2e/stock_dev_loop (l10n, intl, plugins, an
# image, a font, a shader). Bundles file by file and by part, the compile commands (stock's from shims around the SDK's
# binaries), action times, the icon fonts, and the edit loop. Main's rules only ($BASE): nothing in the rules changes.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=900 SMOKE_LIMIT=420
export SHIMLOG="" F="$RUNNER_TEMP/flutter" PATH="$RUNNER_TEMP/flutter/bin:$PATH"
. "$L/sections.sh"
say() { tee -a "$S"; }
# app name | workspace | stock copy | bazel target (js) | bazel target (wasm)
APPS="wex loop"
ws() { echo "$T/ws_$1"; }; st() { echo "$T/stock_$1"; }
tjs() { case "$1" in wex) echo lab_js ;; loop) echo web_js ;; esac; }
twasm() { case "$1" in wex) echo app_wasm ;; loop) echo web ;; esac; }
check() {
  for f in wex_ws loop_ws webcmp cmds logs; do python3 -m py_compile "$L/$f.py"; done
  python3 "$L/wex_ws.py" "$(ws wex)" "$BASE"; python3 "$L/loop_ws.py" "$(ws loop)" "$BASE"
  local a; for a in $APPS; do cd "$(ws $a)"; last 2 bazel build --nobuild -c opt "//:$(tjs $a)" "//:$(twasm $a)"; done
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
  local t=$SECONDS a
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 3 flutter --version; last 3 flutter precache --web; echo "Flutter: $((SECONDS - t)) s"
  ls "$F/bin/cache/dart-sdk/bin" "$F/bin/cache/artifacts/engine/linux-x64" | head -60
  shim "$F/bin/cache/dart-sdk/bin/dart" "$F/bin/cache/dart-sdk/bin/dartaotruntime" "$F/bin/cache/dart-sdk/bin/utils/wasm-opt" \
    "$F/bin/cache/artifacts/engine/linux-x64/font-subset"
  export SHIMLOG="$T/shim-setup.log"; flutter --version > /dev/null; export SHIMLOG=""; cut -c1-200 "$T/shim-setup.log" || true
  for a in $APPS; do
    rm -rf "$(st $a)"; mkdir -p "$(st $a)"
    (cd "$(ws $a)" && tar --exclude='./bazel-*' -cf - .) | (cd "$(st $a)" && tar xf -)
    cd "$(st $a)"; last 3 flutter pub get
  done
}
bazel_builds() {
  local a d t k tg out
  for a in $APPS; do
    cd "$(ws $a)"; t=$SECONDS
    last 3 bazel build -c opt --profile="$O/$a-first.json.gz" "//:$(tjs $a)" "//:$(twasm $a)"
    echo "bazel first -c opt build of $a (js + wasm apps, with fetches and tools built from source): $((SECONDS - t)) s" | say
    python3 "$L/logs.py" "$a: first -c opt build, actions by mnemonic" "$O/$a-first.json.gz" | head -30
    for k in js wasm; do
      tg=$($( [ $k = js ] && echo tjs || echo twasm) $a)
      bazel aquery -c opt "mnemonic(\"FlutterDart2JS|FlutterDart2Wasm|FlutterDart2JSCFE|FlutterWebBundle\", //:$tg)" --include_param_files --output=jsonproto > "$O/aq-$a-$k.json" 2> /dev/null
      out=$(bazel cquery -c opt --output=files "//:$tg" 2> /dev/null | grep "_web$" | head -1)
      rm -rf "$T/out/bazel-$a-$k"; mkdir -p "$T/out"; cp -rL "$out" "$T/out/bazel-$a-$k"
      echo "$a $k: $out $(du -sb "$T/out/bazel-$a-$k" | cut -f1) B"
    done
  done
}
stock_builds() {
  local a k t
  for a in $APPS; do
    cd "$(st $a)"
    for k in js wasm; do
      rm -rf build/web; t=$SECONDS
      export SHIMLOG="$T/shim-$a-$k.log"; last 3 flutter build web --release $([ $k = wasm ] && echo --wasm); export SHIMLOG=""
      echo "stock flutter build web $([ $k = wasm ] && echo --wasm) of $a (first, tool and pub warm): $((SECONDS - t)) s" | say
      rm -rf "$T/out/stock-$a-$k"; cp -r build/web "$T/out/stock-$a-$k"
      cut -f1,2 "$T/shim-$a-$k.log" | tr '\n' ' '; echo
    done
  done
  cp "$T"/shim-*.log "$O/"
}
compare() {
  local a k
  for a in $APPS; do for k in js wasm; do
    python3 "$L/webcmp.py" "$a $k: stock flutter build web$([ $k = wasm ] && echo ' --wasm') against the rules' //:$($( [ $k = js ] && echo tjs || echo twasm) $a) (-c opt)" "$T/out/stock-$a-$k" "$T/out/bazel-$a-$k" | tee "$O/cmp-$a-$k.md" | say
    python3 "$L/cmds.py" "$a $k: compile commands" "$T/shim-$a-$k.log" "$O/aq-$a-$k.json" | tee "$O/cmds-$a-$k.md"
  done; done
  echo "#### icon fonts"; find "$T/out" -name "*.otf" -o -name "*.ttf" | sort | xargs ls -l | awk '{print $5, $9}' | sed "s#$T/out/##" | say
}
edit_app() { python3 - "$1" "$2" <<'Q'
import re, sys
p, n = sys.argv[1] + "/lib/main.dart", sys.argv[2]; s = open(p).read()
t = re.sub(r"tooltip: 'Increment[^']*'", f"tooltip: 'Increment {n}'", s) if "tooltip: 'Increment" in s else re.sub(r"Text\('temp[0-9]*: ", f"Text('temp{n}: ", s)
assert t != s; open(p, "w").write(t)
Q
}
loop() { # a release edit: stock rebuild against bazel rebuild, same edit, 3 rounds, per compiler
  local a=wex k r t1 t2 tg
  for k in js wasm; do
    tg=$($( [ $k = js ] && echo tjs || echo twasm) $a)
    for r in 1 2 3; do
      edit_app "$(st $a)" "$k$r"; edit_app "$(ws $a)" "$k$r"
      cd "$(st $a)"; t1=$(date +%s.%N); export SHIMLOG="$T/shim-loop-$k$r.log"; flutter build web --release $([ $k = wasm ] && echo --wasm) > "$T/loop.log" 2>&1 || { tail -50 "$T/loop.log"; return 1; }; t1=$(awk "BEGIN{print $(date +%s.%N)-$t1}")
      cd "$(ws $a)"; t2=$(date +%s.%N); bazel build -c opt --profile="$O/loop-$k$r.json.gz" "//:$tg" > "$T/loop.log" 2>&1 || { tail -50 "$T/loop.log"; return 1; }; t2=$(awk "BEGIN{print $(date +%s.%N)-$t2}")
      echo "| $a $k edit $r | stock $t1 s | bazel $t2 s | stock steps: $(cut -f1,2 "$T/shim-loop-$k$r.log" | grep -v "	dart$" | tr '\t\n' ': ') |" | say
      GITHUB_STEP_SUMMARY=/dev/null python3 "$L/logs.py" "$a $k edit $r" "$O/loop-$k$r.json.gz" | grep -E "^\| Flutter|^critical" | head -8
    done
  done
}
smoke check
section setup setup
section bazel bazel_builds
section stock stock_builds setup
section compare compare bazel stock
section loop loop bazel stock
for a in $APPS; do (cd "$(ws $a)" && bazel shutdown) || true; done
finish
