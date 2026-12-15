#!/usr/bin/env bash
# L5 dev-extgen (dev-parity round 7): a GENERATED Dart source in an external module (extgen_ws.py) in the flutter_dev dev loop.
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
  sudo apt-get update -qq > "$T/aptu.log" 2>&1 || true
  sudo apt-get install -y -qq clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev xvfb > "$T/apt.log" 2>&1 || { tail -20 "$T/apt.log"; return 1; }
  echo "apt: $((SECONDS - t)) s"; t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F" || return 1
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  flutter --version 2>&1 | tail -3; flutter precache --linux > /dev/null 2>&1 || true; echo "Flutter: $((SECONDS - t)) s"
}
wait_setup() {
  local i; for i in $(seq 1 600); do [ -e "$T/setup.rc" ] && break; sleep 2; done
  cat "$T/setup.log"; [ "$(cat "$T/setup.rc" 2> /dev/null)" = 0 ] || { echo "setup failed"; return 1; }
}
xvfb() { pgrep Xvfb > /dev/null || { (Xvfb :99 -screen 0 1280x800x24 > "$T/xvfb.log" 2>&1 &); sleep 2; }; export DISPLAY=:99; }
exe_of() { # TARGET: the desktop executable named like the target among its outputs
  local n="${1##*:}" f; for f in $(bazel cquery -c dbg --output=files "$1" 2> /dev/null); do
    if [ -f "$f" ] && [ -x "$f" ] && [ "$(basename "$f")" = "$n" ]; then echo "$PWD/$f"; return 0; fi
    if [ -d "$f" ] && [ -x "$f/$n" ]; then echo "$PWD/$f/$n"; return 0; fi
  done; bazel cquery -c dbg --output=files "$1" 2> /dev/null | head -20; return 1
}
check() {
  for f in loop_ws webdbg_ws devpar_ws extgen_ws devprobe; do python3 -m py_compile "$L/$f.py"; done
  python3 "$L/loop_ws.py" "$W" "$BASE"; python3 "$L/webdbg_ws.py" "$W" > /dev/null; python3 "$L/devpar_ws.py" "$W" > /dev/null
  python3 "$L/extgen_ws.py" "$W" "$RUNNER_TEMP/extgen"
  (set +e; setup > "$T/setup.log" 2>&1; echo $? > "$T/setup.rc") &
  cd "$W"; last 3 bazel build -c dbg --nobuild //:app_linux @rules_flutter//tools/flutter_dev
}
FD=(bazel run @rules_flutter//tools/flutter_dev -- run)
x_bazel() { # the truth: the Bazel-built debug Linux app with the external generated source
  cd "$W"; local t=$SECONDS
  last 5 bazel build -c dbg //:app_linux; echo "bazel build -c dbg //:app_linux: $((SECONDS - t)) s" | say
  local x; x=$(exe_of //:app_linux); echo "exe: $x"; wait_setup > /dev/null; xvfb
  python3 "$L/devprobe.py" "$D" bazel-linux-extgen exe "$x"
}
x_dev() { # flutter_dev's dev loop of the same target: launch (Bazel kernel), its own restart, R
  wait_setup; xvfb; cd "$W"
  python3 "$L/devprobe.py" "$D" fdev-linux-extgen desk "$W" -- "${FD[@]}" --bazel-target=//:app_linux --bazel-flutter="$F" -d linux
  echo "== package config entry of extgen (flutter_dev)"
  python3 -c "import json,sys; d=json.load(open(sys.argv[1])); [print(p['name'], p['rootUri']) for p in d['packages'] if p['name'] in ('extgen','counter_lib')]" "$W/.dart_tool/package_config.json" || true
  local ob; ob=$(bazel info output_base 2> /dev/null); echo "== $ob/external/extgen+/lib:"; ls -la "$ob/external/extgen+/lib" 2>&1 || true
  echo "== gen.dart outputs:"; find -L bazel-out/ -path '*extgen+/lib/gen.dart' 2> /dev/null | head || true
  echo "== links flutter_dev made:"; cat "$W/.dart_tool/flutter_dev/state.json" 2> /dev/null | head -20 || true
  ls -la "$W/external" 2>&1 | head -5 || true
}
summary() {
  python3 - "$D" <<'Q' | say
import json, glob, os, sys
print("| run | phase | rdf lines |\n|---|---|---|")
for f in sorted(glob.glob(f"{sys.argv[1]}/*.json")):
    d = json.load(open(f)); extra = {k: d.get(k) for k in ("rc", "launched", "auto_restart", "restart_seen", "error", "alive_after_25s", "flutter_dev_lines") if k in d}
    print(f"| {d['name']} | flags | {json.dumps(extra)[:1500]} |")
    for ph, lines in d["phases"].items():
        u = list(dict.fromkeys(l.replace("console ", "") for l in lines))
        print(f"| {d['name']} | {ph} | {'<br>'.join(x[:330] for x in u[-4:])} |")
Q
}

smoke check
SECTION_LIMIT=900 section xb x_bazel
SECTION_LIMIT=600 section xd x_dev
section sum summary
(cd "$W" && bazel shutdown) || true
finish
