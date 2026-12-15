#!/usr/bin/env bash
# L5 tester-assets: the bundle a flutter_test reads and the debug Linux bundle, against stock, Flutter 3.47.7, main's rules ($BASE).
# App: e2e/stock_dev_loop (loop_ws.py) + ap_ws.py (variants, nested folders, odd names, hidden file, platform/flavor entries,
# 40 assets through a transformer + one through two, fonts with weights/styles, a path package with assets/fonts/shader, l10n
# with 6 locales and options). Rules `bazel build -c opt` against `flutter build linux --release [--flavor alpha]` and
# `flutter build web --release`: flutter_assets / assets file by file, AssetManifest.bin decoded, FontManifest, NOTICES,
# shaders; gen-l10n output file by file. Then the cost: an .arb edit (FlutterGenL10n, with and without `format`) and an asset
# edit with and without the transformer, against stock `flutter gen-l10n` and stock's per-asset transformer runs.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY" O="$GITHUB_WORKSPACE/optlab-out" SECTION_LIMIT=900 SMOKE_LIMIT=420
export SHIMLOG="" F="$RUNNER_TEMP/flutter" PATH="$RUNNER_TEMP/flutter/bin:$PATH" W="$RUNNER_TEMP/ws" ST="$RUNNER_TEMP/stock" N=40
. "$L/sections.sh"
say() { tee -a "$S"; }
now() { date +%s.%N; }
since() { awk "BEGIN{printf \"%.2f\", $(date +%s.%N)-$1}"; }
TARGETS="//:project_files_test //:tester_full_test //:app_linux"

shim() { # each binary named logs "seconds<TAB>name<TAB>argv" to $SHIMLOG after it ends
  local b; for b; do
    [ -e "$b" ] || { echo "no $b"; continue; }
    mv "$b" "$b.real"
    printf '#!/bin/bash\ns=$(date +%%s.%%N); "%s.real" "$@"; rc=$?; e=$(date +%%s.%%N)\n[ -z "$SHIMLOG" ] || printf "%%s\\t%%s\\t%%s\\n" "$(awk "BEGIN{print $e-$s}")" "%s" "$*" >> "$SHIMLOG"; exit $rc\n' "$b" "$(basename "$b")" > "$b"
    chmod +x "$b"
  done
}
setup() { # in the background from the start; the stock section waits for $T/setup.rc
  local t=$SECONDS
  sudo apt-get update -qq > /dev/null 2>&1 || true
  sudo apt-get install -y -qq clang cmake ninja-build pkg-config g++ libgtk-3-dev liblzma-dev > "$T/apt.log" 2>&1 || { tail -30 "$T/apt.log"; return 1; }
  echo "apt: $((SECONDS - t)) s"; t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F" || return 1
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  flutter --version 2>&1 | tail -3; flutter precache --linux --web > /dev/null 2>&1; echo "Flutter: $((SECONDS - t)) s"
  shim "$F/bin/cache/dart-sdk/bin/dart"
  rm -rf "$ST"; mkdir -p "$ST"; (cd "$W" && tar --exclude='./bazel-*' -cf - .) | (cd "$ST" && tar xf -)
  cd "$ST"; flutter pub get > "$T/pubget.log" 2>&1 || { tail -30 "$T/pubget.log"; return 1; }; tail -3 "$T/pubget.log"
  echo "#### pubspec.lock: the hand-written lab entries against pub's"; diff "$W/pubspec.lock" "$ST/pubspec.lock" && echo "lock unchanged by pub get" || true
}

check() {
  for f in loop_ws ap_ws treecmp logs; do python3 -m py_compile "$L/$f.py"; done
  python3 "$L/loop_ws.py" "$W" "$BASE"; python3 "$L/ap_ws.py" "$W" "$N"
  (set +e; setup > "$T/setup.log" 2>&1; echo $? > "$T/setup.rc") &
  cd "$W"; bazel build --nobuild --keep_going $TARGETS > "$T/nobuild.log" 2>&1 || { echo "analysis has errors (the bazel section keeps going):"; grep -E "^ERROR|^WARNING: .*l10n" "$T/nobuild.log" | head -30 || true; }
  tail -3 "$T/nobuild.log"
}
bazel_builds() {
  cd "$W"; local t rc=0 d; t=$(now); mkdir -p "$T/out"
  bazel test --keep_going --test_output=errors //:project_files_test //:tester_full_test > "$T/test.log" 2>&1 || rc=$?
  echo "bazel test of the two tests with the project's pubspec: rc $rc, $(since "$t") s" | say
  grep -E "^//:|PASSED|FAILED|NO STATUS|ERROR" "$T/test.log" | head -20 || true; [ $rc = 0 ] || tail -60 "$T/test.log"
  for d in project_files_test tester_full_test; do
    f=$(find -L bazel-out/ -type d -name flutter_assets -path "*${d}*" 2> /dev/null | grep -v runfiles | head -1) || true
    echo "$d: tree $f"; [ -n "$f" ] && { rm -rf "$T/out/bazel-$d"; cp -rL "$f" "$T/out/bazel-$d"; }
    find -L bazel-out/ -type d -name flutter_assets -path "*${d}*" 2> /dev/null | head -4 || true
  done
  t=$(now); bazel build -c dbg //:app_linux > "$T/dbg.log" 2>&1 || { tail -40 "$T/dbg.log"; return 1; }
  echo "bazel build -c dbg //:app_linux: $(since "$t") s" | say
  f=$(bazel cquery -c dbg --output=files //:app_linux 2> /dev/null | head -1); rm -rf "$T/out/bazel-linux-dbg"; cp -rL "$f" "$T/out/bazel-linux-dbg"
  ls "$T/out"
}
stock_builds() {
  local i; for i in $(seq 1 600); do [ -e "$T/setup.rc" ] && break; sleep 2; done
  cat "$T/setup.log"; [ "$(cat "$T/setup.rc" 2> /dev/null)" = 0 ] || { echo "setup failed"; return 1; }
  cd "$ST"; local t rc=0
  t=$(now); flutter test test/project_files_test.dart > "$T/stock-test.log" 2>&1 || rc=$?
  echo "stock flutter test test/project_files_test.dart: $(since "$t") s, rc $rc" | say; tail -5 "$T/stock-test.log"
  rm -rf "$T/out/stock-tester"; cp -r build/unit_test_assets "$T/out/stock-tester" || true
  rm -rf build/linux; t=$(now); rc=0; flutter build linux --debug > "$T/stock-dbg.log" 2>&1 || rc=$?
  echo "stock flutter build linux --debug: $(since "$t") s, rc $rc" | say; [ $rc = 0 ] || tail -40 "$T/stock-dbg.log"
  rm -rf "$T/out/stock-linux-dbg"; cp -r build/linux/x64/debug/bundle "$T/out/stock-linux-dbg" || true
  ls -la "$T/out"
}
compare() {
  cd "$T/out"
  python3 "$L/treecmp.py" "flutter_test bundle (deps: flutter, flutter_test) against stock flutter test's unit_test_assets" stock-tester bazel-project_files_test --json "$O/cmp-tester.json" | tee "$O/cmp-tester.md" || true
  python3 "$L/treecmp.py" "flutter_test bundle (deps + counter_lib, lab_assets) against stock flutter test's unit_test_assets" stock-tester bazel-tester_full_test --json "$O/cmp-tester-full.json" | tee "$O/cmp-tester-full.md" || true
  python3 "$L/treecmp.py" "Linux debug flutter_assets: stock flutter build linux --debug against bazel build -c dbg" stock-linux-dbg/data/flutter_assets bazel-linux-dbg/data/flutter_assets --json "$O/cmp-dbg.json" | tee "$O/cmp-dbg.md" || true
  python3 - "$O" <<'Q' | say
import json, sys
print("| comparison | same | only stock | only rules | differ | manifests |\n|---|---|---|---|---|---|")
for n in ("tester", "tester-full", "dbg"):
    try: r = json.load(open(f"{sys.argv[1]}/cmp-{n}.json"))
    except Exception as e: print(f"| {n} | - | - | - | - | {e} |"); continue
    print(f"| {r['title']} | {r['same']} | {', '.join(r['only_stock'])[:400]} | {', '.join(r['only_bazel'])[:400]} | {', '.join(r['differ'])[:300]} | {json.dumps(r['manifest'])[:400]} |")
Q
  mkdir -p "$O/trees"; tar -czf "$O/trees/out.tgz" stock-tester bazel-project_files_test bazel-tester_full_test 2> /dev/null || true
}

smoke check
section bazel bazel_builds
section stock stock_builds
section compare compare bazel stock
(cd "$W" && bazel shutdown) || true
finish
