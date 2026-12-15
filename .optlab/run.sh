#!/usr/bin/env bash
# L5 wasm-opt: the rules' release dart2wasm compile never runs wasm-opt (web_template calls the compiler snapshot with `-O2` and
# without the `opt` phase that `dart compile wasm` adds). A = main, B = web_template spelling the level out and asking for the
# phase from -O1 up. Per Flutter line: a small program three ways (dartdev, A, B). Flutter 3.47.7 apps (e2e/web_example and the
# larger e2e/stock_dev_loop): main.dart.wasm of A, B and stock `flutter build web --wasm`; B and stock booted in headless Chrome;
# the covering tests; the cost of the extra wasm-opt on a release edit.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=900 SMOKE_LIMIT=420
export F="$RUNNER_TEMP/flutter" PATH="$RUNNER_TEMP/flutter/bin:$PATH"
. "$L/sections.sh"
say() { tee -a "$S"; }
ws() { echo "$T/ws_$1_$2"; } # APP SIDE
tg() { case "$1" in wex) echo app_wasm ;; loop) echo web ;; esac; }
gen() { case "$1" in wex) python3 "$L/wex_ws.py" "$2" "$3" ;; loop) python3 "$L/loop_ws.py" "$2" "$3" ;; esac; }
check() {
  for f in wex_ws loop_ws webcmp boot logs; do python3 -m py_compile "$L/$f.py"; done; bash -n "$L/lines.sh"
  local a s; for a in loop wex; do for s in A B; do gen $a "$(ws $a $s)" "$([ $s = A ] && echo "$BASE" || echo "$HEAD")"; done; done
  for s in A B; do cd "$(ws loop $s)"; last 2 bazel build --nobuild -c opt //:web; done
}
lines() { bash "$L/lines.sh" "$T/lines" | say; }
setup() {
  local t=$SECONDS a
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 3 flutter --version; last 3 flutter precache --web; echo "Flutter: $((SECONDS - t)) s"
  for a in loop wex; do
    rm -rf "$T/stock_$a"; mkdir -p "$T/stock_$a"; (cd "$(ws $a A)" && tar --exclude='./bazel-*' -cf - .) | (cd "$T/stock_$a" && tar xf -)
    cd "$T/stock_$a"; last 3 flutter pub get; t=$SECONDS; last 3 flutter build web --release --wasm; echo "stock --wasm $a: $((SECONDS - t)) s"
  done
}
build() {
  local a s t out
  for a in loop wex; do for s in A B; do
    cd "$(ws $a $s)"; t=$SECONDS
    last 3 bazel build -c opt --profile="$O/$a-$s.json.gz" "//:$(tg $a)"
    echo "$a $s: first -c opt build $((SECONDS - t)) s; FlutterDart2Wasm $(python3 "$L/logs.py" x "$O/$a-$s.json.gz" 2> /dev/null | grep -m1 "^| FlutterDart2Wasm " | cut -d'|' -f4) s" | say
    out=$(bazel cquery -c opt --output=files "//:$(tg $a)" 2> /dev/null | grep "_web$" | head -1)
    rm -rf "$T/out/$a-$s"; mkdir -p "$T/out"; cp -rL "$out" "$T/out/$a-$s"
  done; done
  echo "| app | main.dart.wasm stock | A (main) | B (fix) | B same bytes as stock | A gz | B gz | stock gz |" | say; echo "|---|---|---|---|---|---|---|---|" | say
  for a in loop wex; do
    local st="$T/stock_$a/build/web/main.dart.wasm" fa="$T/out/$a-A/main.dart.wasm" fb="$T/out/$a-B/main.dart.wasm"
    echo "| $a | $(stat -c %s "$st") | $(stat -c %s "$fa") | $(stat -c %s "$fb") | $(cmp -s "$st" "$fb" && echo yes || echo NO) | $(gzip -9c "$fa" | wc -c) | $(gzip -9c "$fb" | wc -c) | $(gzip -9c "$st" | wc -c) |" | say
    python3 "$L/webcmp.py" "$a: stock flutter build web --wasm against B (the fix)" "$T/stock_$a/build/web" "$T/out/$a-B" | grep -v "| yes |$" | head -40
  done
}
boot() { python3 "$L/boot.py" loop-stock "$T/stock_loop/build/web" loop-B "$T/out/loop-B" loop-A "$T/out/loop-A"; }
tests() {
  cd "$HEAD/rules_flutter"; last 25 bazel test //flutter/private/tools:web_template_test //flutter/tests:web_test --test_output=errors
  bazel shutdown
}
edit_app() { python3 - "$1" "$2" <<'Q'
import re, sys
p, n = sys.argv[1] + "/lib/main.dart", sys.argv[2]; s = open(p).read()
t = re.sub(r"Text\('temp[0-9]*: ", f"Text('temp{n}: ", s); assert t != s; open(p, "w").write(t)
Q
}
export -f edit_app
timing() { # a release edit of the larger app: A against B, the same edit on both sides
  python3 "$AB" --name loop_release_wasm_edit_main_vs_fix --pairs 5 --warmup 0 \
    --prep-a "edit_app $(ws loop A) \$RANDOM" --prep-b "edit_app $(ws loop B) \$RANDOM" \
    --a "cd $(ws loop A) && bazel build -c opt //:web" --b "cd $(ws loop B) && bazel build -c opt //:web"
}
smoke check
section lines lines
section setup setup
section build build setup
section boot boot build
section tests tests
section timing timing build
for a in loop wex; do for s in A B; do (cd "$(ws $a $s)" && bazel shutdown) || true; done; done
finish
