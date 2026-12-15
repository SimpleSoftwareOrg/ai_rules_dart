#!/usr/bin/env bash
# L5 dev-parity: does flutter_dev's dev loop run what Bazel built? Flutter 3.47.7, main's rules ($BASE).
# W = e2e/stock_dev_loop (loop_ws.py + webdbg_ws.py + devpar_ws.py): app_flutter with main = lib/main_dev.dart, flavor "dev",
#     defines (one with a comma) + defines_files, a dev-only flavored asset; web_js with the same main/defines + web_defines.
# H = e2e/build_hooks (hooks_ws.py): code assets from build hooks, native_add a pub `path:` package of the hub.
# Each app prints `rdf-...` lines on every build (devprobe.py): the Bazel binary/bundle is the truth; the dev loops are read
# after launch (+ flutter_dev's own restart), after an edit + `r` (a path package and an app file), after `R`.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=1000 SMOKE_LIMIT=420
export F="$RUNNER_TEMP/flutter" PATH="$RUNNER_TEMP/flutter/bin:$PATH" W="$RUNNER_TEMP/ws" ST="$RUNNER_TEMP/stock" B="$RUNNER_TEMP/out"
. "$L/sections.sh"
say() { tee -a "$S"; }
mkdir -p "$B" "$O/web" "$O/dev"
export H="$RUNNER_TEMP/hooks" D="$O/dev"

setup() { # in the background from the start; the stock sections wait for $T/setup.rc
  local t=$SECONDS
  python3 -m pip install -q playwright > "$T/pip.log" 2>&1 || { tail -20 "$T/pip.log"; return 1; }
  python3 -m playwright install --with-deps chromium > "$T/pw.log" 2>&1 || { tail -20 "$T/pw.log"; return 1; }
  sudo apt-get install -y -qq clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev xvfb imagemagick > "$T/apt.log" 2>&1 || { tail -20 "$T/apt.log"; return 1; }
  echo "playwright: $((SECONDS - t)) s"; t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F" || return 1
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  flutter --version 2>&1 | tail -3; flutter precache --web --linux > /dev/null 2>&1 || true; echo "Flutter: $((SECONDS - t)) s"
  rm -rf "$ST"; mkdir -p "$ST"; (cd "$W" && tar --exclude='./bazel-*' -cf - .) | (cd "$ST" && tar xf -)
  cd "$ST"; flutter pub get > "$T/pubget.log" 2>&1 || { tail -30 "$T/pubget.log"; return 1; }; tail -2 "$T/pubget.log"
}
wait_setup() {
  local i; for i in $(seq 1 600); do [ -e "$T/setup.rc" ] && break; sleep 2; done
  cat "$T/setup.log"; [ "$(cat "$T/setup.rc" 2> /dev/null)" = 0 ] || { echo "setup failed"; return 1; }
}
check() {
  for f in loop_ws webdbg_ws devpar_ws hooks_ws devprobe; do python3 -m py_compile "$L/$f.py"; done
  python3 "$L/loop_ws.py" "$W" "$BASE"; python3 "$L/webdbg_ws.py" "$W" > /dev/null; python3 "$L/devpar_ws.py" "$W"
  python3 "$L/hooks_ws.py" "$H" "$BASE"
  (set +e; setup > "$T/setup.log" 2>&1; echo $? > "$T/setup.rc") &
  cd "$W"; last 3 bazel build -c dbg --nobuild //:app_linux @rules_flutter//tools/flutter_dev
}
xvfb() { pgrep Xvfb > /dev/null || { (Xvfb :99 -screen 0 1280x800x24 > "$T/xvfb.log" 2>&1 &); sleep 2; }; export DISPLAY=:99; }
exe_of() { # TARGET: the desktop executable named like the target among its outputs
  local n="${1##*:}" f; for f in $(bazel cquery -c dbg --output=files "$1" 2> /dev/null); do
    if [ -f "$f" ] && [ -x "$f" ] && [ "$(basename "$f")" = "$n" ]; then echo "$PWD/$f"; return 0; fi
    if [ -d "$f" ] && [ -x "$f/$n" ]; then echo "$PWD/$f/$n"; return 0; fi
  done; bazel cquery -c dbg --output=files "$1" 2> /dev/null | head -20; return 1
}
w_bazel() { # the truth: the Bazel-built debug Linux app run as it is, and the debug web_js bundle
  cd "$W"; local t=$SECONDS
  last 5 bazel build -c dbg //:app_linux //:web_js; echo "bazel build -c dbg //:app_linux //:web_js: $((SECONDS - t)) s" | say
  local d; d=$(bazel cquery -c dbg --output=files //:web_js 2> /dev/null | while read -r f; do if [ -f "$f/index.html" ]; then echo "$f"; fi; done | head -1) || true
  rm -rf "$B/web-js"; cp -rL "$d" "$B/web-js"; ls "$B/web-js" | head -20
  grep -o '<meta name="rdf-web"[^>]*>' "$B/web-js/index.html" || true
  local x; x=$(exe_of //:app_linux); echo "exe: $x"; wait_setup > /dev/null; xvfb
  python3 "$L/devprobe.py" "$D" bazel-linux exe "$x"
}
w_static_web() { wait_setup; python3 "$L/devprobe.py" "$D" bazel-web-js static "$B/web-js"; }
FD=(bazel run @rules_flutter//tools/flutter_dev -- run)
EDITS=("packages/counter_lib/lib/counter_lib.dart:'lib0':'lib1'")
w_dev_desk() {
  wait_setup; xvfb; cd "$W"
  python3 "$L/devprobe.py" "$D" fdev-linux desk "$W" "${EDITS[@]}" -- "${FD[@]}" --bazel-target=//:app_linux --bazel-flutter="$F" -d linux
  python3 -c "import json,sys; d=json.load(open(sys.argv[1])); [print(p['name'], p['rootUri'][:150]) for p in d['packages'] if p['name'] in ('counter','counter_lib','counter_plugin')]" "$W/.dart_tool/package_config.json" || true
}
w_dev_desk_appedit() { # an edit of the file that reads FLUTTER_APP_FLAVOR itself, then `r`
  wait_setup; xvfb; cd "$W"
  python3 "$L/devprobe.py" "$D" fdev-linux-appedit desk "$W" "lib/diag.dart:String flavorAsset = '?';:String flavorAsset = '?'; // edited" -- \
    "${FD[@]}" --bazel-target=//:app_linux --bazel-flutter="$F" -d linux
}
w_dev_web() {
  wait_setup; cd "$W"
  python3 "$L/devprobe.py" "$D" fdev-web web "$W" "${EDITS[@]}" -- "${FD[@]}" --bazel-target=//:app_flutter --bazel-flutter="$F" \
    -d web-server --web-port 8302 --web-hostname 127.0.0.1
}
w_dev_web_target() { # the web app's own target, whose main, defines and web_defines differ from app_flutter's
  wait_setup; cd "$W"
  python3 "$L/devprobe.py" "$D" fdev-web-webjs web "$W" -- "${FD[@]}" --bazel-target=//:web_js --bazel-flutter="$F" \
    -d web-server --web-port 8303 --web-hostname 127.0.0.1
}
STOCK=(-t lib/main_dev.dart --dart-define=RDF_DEF=attr --dart-define=RDF_COMMA=a,b --dart-define-from-file=defs.json)
w_stock_desk() {
  wait_setup; xvfb; cd "$ST"
  python3 "$L/devprobe.py" "$D" stock-linux-flavor desk "$ST" "${EDITS[@]}" -- flutter run -d linux --flavor dev "${STOCK[@]}"
}
w_stock_web() {
  wait_setup; cd "$ST"
  python3 "$L/devprobe.py" "$D" stock-web-flavor web "$ST" "${EDITS[@]}" -- flutter run -d web-server --web-port 8304 \
    --web-hostname 127.0.0.1 --flavor dev "${STOCK[@]}"
}
h_bazel() {
  cd "$H"; local t=$SECONDS
  last 5 bazel build -c dbg //:app_linux @rules_flutter//tools/flutter_dev; echo "hooks: bazel build -c dbg //:app_linux: $((SECONDS - t)) s" | say
  local x; x=$(exe_of //:app_linux); echo "exe: $x"; ls -la "$(dirname "$x")" "$(dirname "$x")/lib" 2> /dev/null | head -30; wait_setup > /dev/null; xvfb
  python3 "$L/devprobe.py" "$D" hooks-bazel-linux exe "$x"
  find "$(dirname "$x")" -name NativeAssetsManifest.json -exec cat {} \; 2> /dev/null | head -c 1500 || true
}
h_dev() {
  wait_setup; xvfb; cd "$H"
  python3 "$L/devprobe.py" "$D" hooks-fdev-linux desk "$H" "native_add/lib/native_add.dart:'na0':'na1'" -- "${FD[@]}" \
    --bazel-target=//:app_linux --bazel-flutter="$F" -d linux
  ls -la "$H/.dart_tool" "$H/build" 2> /dev/null | head -30 || true
  find "$H/build" "$H/.dart_tool" -name 'NativeAssetsManifest.json' -o -name '*.so' 2> /dev/null | head -20 || true
  python3 -c "import json,sys; d=json.load(open(sys.argv[1])); [print(p['name'], p['rootUri'][:170]) for p in d['packages'] if p['name'] in ('build_hooks','native_add','native_link','sqlite3')]" "$H/.dart_tool/package_config.json" || true
}
summary() {
  python3 - "$D" <<'Q' | say
import json, glob, os, sys
print("| run | phase | rdf lines |\n|---|---|---|")
for f in sorted(glob.glob(f"{sys.argv[1]}/*.json")):
    d = json.load(open(f)); extra = {k: d.get(k) for k in ("rc", "auto_restart", "reload_seen", "restart_seen", "index_rdf_web", "error", "alive_after_25s") if k in d}
    print(f"| {d['name']} | flags | {json.dumps(extra)[:400]} |")
    for ph, lines in d["phases"].items():
        u = list(dict.fromkeys(l.replace("console ", "") for l in lines))
        print(f"| {d['name']} | {ph} | {'<br>'.join(x[:330] for x in u[-4:])} |")
Q
}

# A new file in a path package during the dev loop, imported by an edit, then r and R.
HNEW=($'lib/main.dart|import \'package:native_add/native_add.dart\';|import \'package:native_add/native_add.dart\';\nimport \'package:native_add/extra.dart\' as extra;' \
  $'lib/main.dart|line = \'mark=${naMark()}|line = \'extra=${extra.extraMark()} mark=${naMark()}')
WNEW=($'lib/diag.dart|import \'package:flutter/services.dart\';|import \'package:counter_lib/extra.dart\' as extra;\nimport \'package:flutter/services.dart\';' \
  $'lib/diag.dart|\'buildName=$_buildName|\'extra=${extra.extraMark()} buildName=$_buildName')
r5_h() { wait_setup; xvfb; cd "$H"
  NEWFILE="native_add/lib/extra.dart|String extraMark() => 'x1';\n" python3 "$L/devprobe.py" "$D" hooks-fdev-newfile desk "$H" "${HNEW[@]}" -- \
    "${FD[@]}" --bazel-target=//:app_linux --bazel-flutter="$F" -d linux
  grep -n -i -E 'error|extra' "$D/hooks-fdev-newfile.log" | head -20 || true
  python3 -c "import json,sys; d=json.load(open(sys.argv[1])); [print(p['name'], p['rootUri'][:170]) for p in d['packages'] if p['name'] in ('native_add','counter_lib')]" "$H/.dart_tool/package_config.json" || true
  ls -la "$(bazel info output_base 2> /dev/null)/external/" 2> /dev/null | grep -i native_add || true
}
r5_w() { wait_setup; xvfb; cd "$W"
  NEWFILE="packages/counter_lib/lib/extra.dart|String extraMark() => 'x1';\n" python3 "$L/devprobe.py" "$D" fdev-linux-newfile desk "$W" "${WNEW[@]}" -- \
    "${FD[@]}" --bazel-target=//:app_linux --bazel-flutter="$F" -d linux -t lib/main_dev.dart
  grep -n -i -E 'error|extra' "$D/fdev-linux-newfile.log" | head -10 || true; }
r5_s() { wait_setup; xvfb; cd "$ST"
  NEWFILE="packages/counter_lib/lib/extra.dart|String extraMark() => 'x1';\n" python3 "$L/devprobe.py" "$D" stock-linux-newfile desk "$ST" "${WNEW[@]}" -- \
    flutter run -d linux --flavor dev "${STOCK[@]}"; }
r5_h_again() { # flutter_dev run again after the new file: does the Bazel side see it (spoke refetched)?
  wait_setup; xvfb; cd "$H"
  printf "String extraMark() => 'x1';\n" > native_add/lib/extra.dart
  sed -i "s#import 'package:native_add/native_add.dart';#import 'package:native_add/native_add.dart';\nimport 'package:native_add/extra.dart' as extra;#; s#line = 'mark=\${naMark()}#line = 'extra=\${extra.extraMark()} mark=\${naMark()}#" lib/main.dart
  grep -n extra lib/main.dart | head
  python3 "$L/devprobe.py" "$D" hooks-fdev-newfile-rerun desk "$H" -- "${FD[@]}" --bazel-target=//:app_linux --bazel-flutter="$F" -d linux
}

smoke check
SECTION_LIMIT=600 section hnew r5_h
SECTION_LIMIT=420 section wnew r5_w
SECTION_LIMIT=300 section snew r5_s
SECTION_LIMIT=420 section hagain r5_h_again hnew
section summary summary
(cd "$W" && bazel shutdown) || true; (cd "$H" && bazel shutdown) || true
finish
