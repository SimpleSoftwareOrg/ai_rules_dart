#!/usr/bin/env bash
# L5 web-debug: web debug output against stock, Flutter 3.47.7, main's rules ($BASE), e2e/stock_dev_loop (loop_ws.py: `web`
# dart2wasm, `web_js` dart2js) + `web_maps`/`web_js_maps` (source_maps = True, webdbg_ws.py).
# 1. bundles: `bazel build -c dbg` (and -c opt for JS maps) against `flutter build web --debug [--wasm] [--source-maps]` and
#    `--release --source-maps`: file by file (treecmp.py), source maps (mapcmp.py: trailer, sources, sourcesContent, paths).
# 2. the static debug bundles in headless Chromium (webdev.py): boot, failed requests, assets/fonts, service worker.
# 4. the Linux desktop dev loop, stock against flutter_dev, under Xvfb: red pixels of the glyph after launch and restarts.
# 3. the dev loop: stock `flutter run -d web-server` against `bazel run //tools/flutter_dev -- run -d web-server`, in Chromium:
#    index.html, bootstrap, service worker, assets, fonts, every source map the scripts name and whether the app's sources resolve.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=1000 SMOKE_LIMIT=420
export F="$RUNNER_TEMP/flutter" PATH="$RUNNER_TEMP/flutter/bin:$PATH" W="$RUNNER_TEMP/ws" ST="$RUNNER_TEMP/stock" B="$RUNNER_TEMP/out"
. "$L/sections.sh"
say() { tee -a "$S"; }
mkdir -p "$B" "$O/web"

setup() { # in the background from the start; the stock sections wait for $T/setup.rc
  local t=$SECONDS
  python3 -m pip install -q playwright > "$T/pip.log" 2>&1 || { tail -20 "$T/pip.log"; return 1; }
  python3 -m playwright install --with-deps chromium > "$T/pw.log" 2>&1 || { tail -20 "$T/pw.log"; return 1; }
  sudo apt-get install -y -qq clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev xvfb imagemagick > "$T/apt.log" 2>&1 || { tail -20 "$T/apt.log"; return 1; }
  echo "playwright: $((SECONDS - t)) s"; t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F" || return 1
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  flutter --version 2>&1 | tail -3; flutter precache --web --linux > /dev/null 2>&1; echo "Flutter: $((SECONDS - t)) s"
  rm -rf "$ST"; mkdir -p "$ST"; (cd "$W" && tar --exclude='./bazel-*' -cf - .) | (cd "$ST" && tar xf -)
  cd "$ST"; flutter pub get > "$T/pubget.log" 2>&1 || { tail -30 "$T/pubget.log"; return 1; }; tail -2 "$T/pubget.log"
}
wait_setup() {
  local i; for i in $(seq 1 600); do [ -e "$T/setup.rc" ] && break; sleep 2; done
  cat "$T/setup.log"; [ "$(cat "$T/setup.rc" 2> /dev/null)" = 0 ] || { echo "setup failed"; return 1; }
}
check() {
  for f in loop_ws webdbg_ws mapcmp treecmp webdev; do python3 -m py_compile "$L/$f.py"; done
  python3 "$L/loop_ws.py" "$W" "$BASE"; python3 "$L/webdbg_ws.py" "$W" > /dev/null
  (set +e; setup > "$T/setup.log" 2>&1; echo $? > "$T/setup.rc") &
  cd "$W"; last 3 bazel build -c dbg --nobuild //:web //:web_js //:web_maps //:web_js_maps //:app_flutter
}
grab() { # MODE TARGET NAME: the bundle directory of TARGET (the output holding index.html) to $B/NAME
  local d; d=$(bazel cquery -c "$1" --output=files "$2" 2> /dev/null | while read -r f; do if [ -f "$f/index.html" ]; then echo "$f"; fi; done | head -1) || true
  echo "$2 (-c $1): $d"; rm -rf "${B:?}/$3"; cp -rL "$d" "$B/$3"
}
bazel_builds() {
  cd "$W"; local t=$SECONDS
  last 3 bazel build -c dbg //:web //:web_js //:web_maps //:web_js_maps; echo "bazel build -c dbg of 4 web apps: $((SECONDS - t)) s" | say
  grab dbg //:web_js bazel-js-dbg; grab dbg //:web bazel-wasm-dbg; grab dbg //:web_js_maps bazel-js-dbg-maps; grab dbg //:web_maps bazel-wasm-dbg-maps
  t=$SECONDS; last 3 bazel build -c opt //:web_js_maps; echo "bazel build -c opt //:web_js_maps: $((SECONDS - t)) s" | say
  grab opt //:web_js_maps bazel-js-rel-maps
  bazel aquery -c dbg 'mnemonic("Dart2JS|Dart2Wasm|FlutterWebCompile.*", //:web_js_maps + //:web_maps)' --output=text 2> /dev/null | grep -E "Mnemonic|Arguments|^  Outputs" | cut -c1-3000 > "$O/web/aquery-maps.txt" || true
  head -c 6000 "$O/web/aquery-maps.txt"; ls "$B"
}
sbuild() { # NAME FLAGS...: stock flutter build web FLAGS -> $B/NAME
  local n="$1" t=$SECONDS rc=0; shift; cd "$ST"; rm -rf build/web
  flutter build web "$@" > "$T/sb-$n.log" 2>&1 || rc=$?
  echo "stock flutter build web $*: rc $rc, $((SECONDS - t)) s" | say; [ $rc = 0 ] || tail -30 "$T/sb-$n.log"
  rm -rf "${B:?}/$n"; [ ! -d build/web ] || cp -r build/web "$B/$n"
}
stock_builds() {
  wait_setup
  sbuild stock-js-dbg --debug
  sbuild stock-js-dbg-maps --debug --source-maps --no-wasm-dry-run
  sbuild stock-wasm-dbg-maps --debug --wasm --source-maps
  sbuild stock-js-rel-maps --release --source-maps --no-wasm-dry-run
  ls "$B"
}
compare() {
  cd "$B"; local p
  for p in js-dbg js-dbg-maps wasm-dbg-maps js-rel-maps; do
    python3 "$L/treecmp.py" "web $p: stock flutter build web against bazel build" "stock-$p" "bazel-$p" --json "$O/web/cmp-$p.json" > "$O/web/cmp-$p.md" 2>&1 || true
    echo "### $p"; head -c 5000 "$O/web/cmp-$p.md"; echo
  done
  python3 - "$O/web" <<'Q' | say
import json, sys
print("| bundle | same | only stock | only rules | differ |\n|---|---|---|---|---|")
for n in ("js-dbg", "js-dbg-maps", "wasm-dbg-maps", "js-rel-maps"):
    try: r = json.load(open(f"{sys.argv[1]}/cmp-{n}.json"))
    except Exception as e: print(f"| {n} | {e} | | | |"); continue
    print(f"| {n} | {r['same']} | {', '.join(r['only_stock'])[:300]} | {', '.join(r['only_bazel'])[:300]} | {', '.join(r['differ'])[:300]} |")
Q
  python3 "$L/mapcmp.py" stock-js-dbg-maps=stock-js-dbg-maps bazel-js-dbg-maps=bazel-js-dbg-maps stock-wasm-dbg-maps=stock-wasm-dbg-maps \
    bazel-wasm-dbg-maps=bazel-wasm-dbg-maps stock-js-rel-maps=stock-js-rel-maps bazel-js-rel-maps=bazel-js-rel-maps stock-js-dbg=stock-js-dbg \
    bazel-js-dbg=bazel-js-dbg bazel-wasm-dbg=bazel-wasm-dbg | tee "$O/web/maps.md"
  for p in stock-*/ bazel-*/; do p=${p%/}; echo "FontManifest $p: $(cat "$p/assets/FontManifest.json" 2> /dev/null)"; done
  for p in stock-js-dbg bazel-js-dbg bazel-wasm-dbg stock-wasm-dbg-maps; do for f in index.html flutter_bootstrap.js; do
    [ -f "$p/$f" ] && cp "$p/$f" "$O/web/$p.$f"; done; done
  tar -czf "$O/web/bundles-small.tgz" --exclude='*.wasm' --exclude='canvaskit' --exclude='main.dart.js' --exclude='*.map' . 2> /dev/null || true
  for p in *-maps; do find "$p" -name '*.map' -size -40M | tar -czf "$O/web/maps-$p.tgz" -T - 2> /dev/null || true; done
}
static_probe() {
  wait_setup; local p
  for p in stock-js-dbg bazel-js-dbg bazel-wasm-dbg stock-wasm-dbg-maps; do
    [ -d "$B/$p" ] && python3 "$L/webdev.py" "$O/web" "static-$p" static "$B/$p" || echo "probe $p failed"
  done
}
devloop_stock() {
  wait_setup
  python3 "$L/webdev.py" "$O/web" dev-stock cmd "$ST" -- flutter run -d web-server --web-port 8301 --web-hostname 127.0.0.1
}
devloop_rules() {
  wait_setup; cd "$W"
  python3 "$L/webdev.py" "$O/web" dev-rules cmd "$W" -- bazel run @rules_flutter//tools/flutter_dev -- run --bazel-target=//:app_flutter \
    --bazel-flutter="$F" -d web-server --web-port 8302 --web-hostname 127.0.0.1
  cat "$W/.dart_tool/package_config.json" | python3 -c "import json,sys; d=json.load(sys.stdin); [print(p['name'], p['rootUri'][:160]) for p in d['packages'][:60]]" > "$O/web/rules-package-config.txt" || true
  head -60 "$O/web/rules-package-config.txt"
}

desk_stock() { # 4. the Linux desktop dev loop: stock `flutter run -d linux` (+ R) against flutter_dev (its own restart + R)
  wait_setup; (Xvfb :99 -screen 0 1280x800x24 > "$T/xvfb.log" 2>&1 &); sleep 2
  DISPLAY=:99 python3 "$L/deskprobe.py" "$O/web" desk-stock "$ST" -- flutter run -d linux
}
desk_rules() {
  wait_setup; pgrep Xvfb > /dev/null || { (Xvfb :99 -screen 0 1280x800x24 > "$T/xvfb.log" 2>&1 &); sleep 2; }
  DISPLAY=:99 python3 "$L/deskprobe.py" "$O/web" desk-rules "$W" -- bazel run @rules_flutter//tools/flutter_dev -- run \
    --bazel-target=//:app_linux --bazel-flutter="$F" -d linux
}

smoke check
section bazel bazel_builds
section stock stock_builds
section compare compare bazel stock
section static static_probe bazel stock
SECTION_LIMIT=420 section devstock devloop_stock
SECTION_LIMIT=600 section devrules devloop_rules
SECTION_LIMIT=600 section deskstock desk_stock
SECTION_LIMIT=900 section deskrules desk_rules
(cd "$W" && bazel shutdown) || true
finish
