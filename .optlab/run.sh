#!/usr/bin/env bash
# L5 asset-parity: asset, font, shader and localisation parity with stock, Flutter 3.47.7, main's rules ($BASE).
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
TARGETS="//:app_linux //:app_linux_alpha //:web_js //:_gen_l10n"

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
  cd "$W"; bazel build --nobuild --keep_going -c opt $TARGETS > "$T/nobuild.log" 2>&1 || { echo "analysis has errors (the bazel section keeps going):"; grep -E "^ERROR|^WARNING: .*l10n" "$T/nobuild.log" | head -30 || true; }
  tail -3 "$T/nobuild.log"
}
copy_out() { # LABEL TARGET: the first output of TARGET (-c opt) to $T/out/LABEL
  local f; f=$(bazel cquery -c opt --output=files "$2" 2> /dev/null | head -1) || true
  [ -n "$f" ] && [ -e "$f" ] || { echo "no output of $2"; return 0; }
  rm -rf "$T/out/$1"; cp -rL "$f" "$T/out/$1"; echo "$2 -> $1 ($(find "$T/out/$1" -type f | wc -l) files)"
}
bazel_builds() {
  cd "$W"; local t; t=$(now); mkdir -p "$T/out"
  bazel build -c opt --keep_going --profile="$O/first.json.gz" --output_groups=+untranslated_messages $TARGETS > "$T/first.log" 2>&1 || { echo "BUILD ERRORS:"; grep -E "^ERROR|FAILED|Error:|error:" "$T/first.log" | head -40 || true; tail -40 "$T/first.log"; }
  echo "bazel first -c opt build (2 Linux bundles, web JS, gen-l10n; fetches and tools from source): $(since "$t") s" | say
  python3 "$L/logs.py" "first -c opt build, actions by mnemonic" "$O/first.json.gz" | head -24
  copy_out bazel-linux //:app_linux; copy_out bazel-linux-alpha //:app_linux_alpha
  local web; web=$(bazel cquery -c opt --output=files //:web_js 2> /dev/null | grep "_web$" | head -1) || true
  [ -n "$web" ] && { rm -rf "$T/out/bazel-web"; cp -rL "$web" "$T/out/bazel-web"; } || echo "no web output"
  mkdir -p "$T/out/bazel-l10n"
  bazel cquery -c opt --output=files --output_groups=+untranslated_messages //:_gen_l10n 2> /dev/null | while read -r f; do
    r=$(echo "$f" | sed 's#^bazel-out/[^/]*/bin/##'); mkdir -p "$T/out/bazel-l10n/$(dirname "$r")"; cp "$f" "$T/out/bazel-l10n/$r" || true; done || true
  (cd "$T/out" && find bazel-l10n -type f | sort)
  echo "#### the FlutterAssets and FlutterGenL10n actions (-c opt)"
  bazel aquery -c opt 'mnemonic("FlutterAssets|FlutterGenL10n", //:app_flutter + //:_gen_l10n)' --output=text 2> /dev/null | grep -E "^action|Mnemonic|  Arguments" | cut -c1-600 | head -12 || true
}
stock_builds() {
  local i; for i in $(seq 1 600); do [ -e "$T/setup.rc" ] && break; sleep 2; done
  cat "$T/setup.log"; [ "$(cat "$T/setup.rc" 2> /dev/null)" = 0 ] || { echo "setup failed"; return 1; }
  cd "$ST"; local t rc
  rm -rf build/linux; t=$(now); rc=0; export SHIMLOG="$T/shim-linux.log"
  flutter build linux --release -v > "$T/stock-linux.log" 2>&1 || rc=$?; export SHIMLOG=""
  echo "stock flutter build linux --release: $(since "$t") s, rc $rc" | say; [ $rc = 0 ] || tail -60 "$T/stock-linux.log"
  rm -rf "$T/out/stock-linux"; cp -r build/linux/x64/release/bundle "$T/out/stock-linux" || true
  mkdir -p "$T/out/stock-l10n/lib/l10n"; cp lib/l10n/*.dart "$T/out/stock-l10n/lib/l10n/" || true; cp untranslated.json "$T/out/stock-l10n/" 2> /dev/null || echo "stock wrote no untranslated.json at the project root"
  t=$(now); rc=0; flutter build linux --release --flavor alpha > "$T/stock-alpha.log" 2>&1 || rc=$?
  echo "stock flutter build linux --release --flavor alpha: $(since "$t") s, rc $rc" | say; [ $rc = 0 ] || tail -40 "$T/stock-alpha.log"
  find build/linux -type d -name flutter_assets | sed 's#^#flutter_assets: #'
  local a; a=$(find build/linux -type d -name flutter_assets -path "*alpha*" | head -1)
  [ -n "$a" ] || a=$(find build/linux -type d -name flutter_assets -newer "$T/stock-linux.log" | head -1)
  [ -n "$a" ] && { rm -rf "$T/out/stock-linux-alpha"; mkdir -p "$T/out/stock-linux-alpha/data"; cp -r "$a" "$T/out/stock-linux-alpha/data/"; echo "alpha from $a"; }
  rm -rf build/web; t=$(now); rc=0; flutter build web --release > "$T/stock-web.log" 2>&1 || rc=$?
  echo "stock flutter build web --release: $(since "$t") s, rc $rc" | say; [ $rc = 0 ] || tail -40 "$T/stock-web.log"
  rm -rf "$T/out/stock-web"; cp -r build/web "$T/out/stock-web" || true
  echo "#### stock: the transformer runs (dart run lab_tx) during the Linux release build"
  grep -P "\trun lab_tx" "$T/shim-linux.log" | awk -F'\t' '{print $1}' | sort -n | awk '{a[NR]=$1; s+=$1} END {if (NR) printf "dart run lab_tx: %d runs, median %.3f s, max %.3f s, sum %.2f s\n", NR, a[int((NR+1)/2)], a[NR], s}' | say || true
  grep -o "Finished transforming asset at path '[^']*' ([0-9]*ms)" "$T/stock-linux.log" | head -5 || true
  grep -c "Finished transforming asset" "$T/stock-linux.log" || true
  grep -E "Synthetic|synthetic|untranslated|l10n" "$T/stock-linux.log" | grep -v "^\[ *+" | head -10 || true
  ls -la "$T/out"
}
compare() {
  cd "$T/out"
  python3 "$L/treecmp.py" "Linux release flutter_assets: stock against the rules" stock-linux/data/flutter_assets bazel-linux/data/flutter_assets --json "$O/cmp-linux.json" | tee "$O/cmp-linux.md" || true
  python3 "$L/treecmp.py" "Linux release --flavor alpha flutter_assets" stock-linux-alpha/data/flutter_assets bazel-linux-alpha/data/flutter_assets --json "$O/cmp-alpha.json" | tee "$O/cmp-alpha.md" || true
  python3 "$L/treecmp.py" "web release (JS): the whole build/web" stock-web bazel-web --json "$O/cmp-web.json" | tee "$O/cmp-web.md" || true
  python3 "$L/treecmp.py" "gen-l10n output: stock flutter build against the rules' FlutterGenL10n" stock-l10n bazel-l10n --json "$O/cmp-l10n.json" | tee "$O/cmp-l10n.md" || true
  echo "#### the transformed assets (first lines)"
  for d in stock-linux bazel-linux; do echo "$d: tx/t000.txt: $(tail -1 "$d/data/flutter_assets/tx/t000.txt" 2> /dev/null); misc/chain.txt: $(tr '\n' '|' < "$d/data/flutter_assets/misc/chain.txt" 2> /dev/null)"; done
  python3 - "$O" <<'Q' | say
import json, sys
print("| comparison | same | only stock | only rules | differ | manifests |\n|---|---|---|---|---|---|")
for n in ("linux", "alpha", "web", "l10n"):
    try: r = json.load(open(f"{sys.argv[1]}/cmp-{n}.json"))
    except Exception as e: print(f"| {n} | - | - | - | - | {e} |"); continue
    print(f"| {r['title']} | {r['same']} | {', '.join(r['only_stock'])[:300]} | {', '.join(r['only_bazel'])[:300]} | {', '.join(r['differ'])[:300]} | {json.dumps(r['manifest'])[:400]} |")
Q
  mkdir -p "$O/trees"; tar -czf "$O/trees/out.tgz" stock-linux/data bazel-linux/data stock-linux-alpha bazel-linux-alpha/data stock-l10n bazel-l10n 2> /dev/null || true
}
prof_line() { # PROFILE LABEL WALL: action seconds by mnemonic
  python3 - "$@" <<'Q'
import gzip, json, sys
p, label, wall = sys.argv[1:4]; d = {}
for e in json.load(gzip.open(p))["traceEvents"]:
    if e.get("ph") == "X" and e.get("cat") == "action processing":
        m = e.get("args", {}).get("mnemonic") or e["name"].split()[0]; d[m] = d.get(m, 0) + e["dur"] / 1e6
print(f"| {label} | {wall} | " + ", ".join(f"{k} {v:.2f}" for k, v in sorted(d.items(), key=lambda x: -x[1])[:6]) + " |")
Q
}
rb() { # LABEL: bazel build -c dbg //:app_flutter, timed, with its actions
  local t; t=$(now); bazel build -c dbg --profile="$T/p.json.gz" //:app_flutter > "$T/b.log" 2>&1 || { tail -40 "$T/b.log"; return 1; }
  prof_line "$T/p.json.gz" "$1" "$(since "$t")" | say
}
arb() { sed -i "s/\"genMark\": \"[^\"]*\"/\"genMark\": \"$2\"/" "$1/lib/l10n/app_en.arb"; }
sg() { # LABEL: stock flutter gen-l10n, timed
  local t; t=$(now); (cd "$ST" && flutter gen-l10n > "$T/g.log" 2>&1) || { tail -20 "$T/g.log"; return 1; }
  echo "| $1 | $(since "$t") | stock flutter gen-l10n |" | say
}
cost() {
  cd "$W"; local r t
  t=$(now); last 2 bazel build -c dbg //:app_flutter; echo "first -c dbg build of //:app_flutter: $(since "$t") s"
  echo "| edit | wall s | actions (summed s) |" | say; echo "|---|---|---|" | say
  for r in 1 2 3 4 5; do arb "$W" "genR$r"; rb "arb edit $r (format on)"; arb "$ST" "genS$r"; sg "arb edit $r (format on)"; done
  echo "format: false" >> "$W/l10n.yaml"; echo "format: false" >> "$ST/l10n.yaml"
  rb "l10n.yaml format: false (untimed)" > /dev/null; sg "format: false (first)" > /dev/null
  for r in 1 2 3 4 5; do arb "$W" "genF$r"; rb "arb edit $r (format off)"; arb "$ST" "genG$r"; sg "arb edit $r (format off)"; done
  for r in 1 2 3 4; do echo "edit $r" >> "$W/tx/t000.txt"; rb "transformed asset edit $r (40 + 1x2 transforms)"; done
  for r in 1 2 3 4; do echo "edit $r" >> "$W/assets/a.txt"; rb "plain asset edit $r (with transformers)"; done
  python3 - "$W/pubspec.yaml" <<'Q'
import sys
p = sys.argv[1]; s = open(p).read()
t = s.replace("    - path: tx/\n      transformers:\n        - package: lab_tx\n          args: ['--tag=one']\n", "    - tx/\n")
t = t.replace("    - path: misc/chain.txt\n      transformers:\n        - package: lab_tx\n          args: ['--tag=A']\n        - package: lab_tx\n          args: ['--tag=B']\n", "    - misc/chain.txt\n")
assert t != s; open(p, "w").write(t)
Q
  rb "pubspec without transformers (untimed)" > /dev/null
  for r in 1 2 3 4; do echo "edit $r" >> "$W/assets/a.txt"; rb "plain asset edit $r (no transformers)"; done
}

smoke check
section bazel bazel_builds
section stock stock_builds
section compare compare bazel stock
# cost: measured in run 49510675336 (format on/off, transformers on/off); not repeated
(cd "$W" && bazel shutdown) || true
finish
