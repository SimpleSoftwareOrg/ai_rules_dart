#!/usr/bin/env bash
# L5 asset-android: the asset bundle of an Android release APK against stock `flutter build apk --release`, e2e/android_template
# (Flutter 3.50.1) with aa_ws.py's assets (variants, nested folders, odd names, hidden file, platform entries, fonts with
# weights/styles, two shaders, one with an include). assets/flutter_assets/ of both APKs file by file (treecmp.py).
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
source "$L/lib/setup.sh"
SECTION_LIMIT=900
P="$BASE/rules_flutter/e2e/android_template"; S="$RUNNER_TEMP/stock/android_template"; F="$RUNNER_TEMP/flutter"
export PATH="$F/bin:$PATH"
say() { tee -a "$GITHUB_STEP_SUMMARY"; }

check() {
  for f in aa_ws treecmp; do python3 -m py_compile "$L/$f.py"; done
  python3 "$L/aa_ws.py" "$P" "$BASE"
  cd "$P"; last 3 bazel build --nobuild -c opt //:android_release_apk
}
bazel_side() {
  cd "$P"; local t=$SECONDS f
  last 5 bazel build -c opt --profile="$O/bazel.json.gz" //:android_release_apk
  echo "Bazel release APK (clean, with fetches): $((SECONDS - t)) s" | say
  f=$(bazel cquery -c opt --output=files //:android_release_apk 2> /dev/null | grep -E "\.apk$" | head -1)
  cp "$f" "$O/bazel-release.apk"; ls -la "$O/bazel-release.apk"
  python3 - "$O/bazel.json.gz" <<'Q' | say
import gzip, json, sys
for e in json.load(gzip.open(sys.argv[1]))["traceEvents"]:
    if e.get("ph") == "X" and (e.get("args") or {}).get("mnemonic") in ("FlutterAssets",):
        print(f"| {e['args']['mnemonic']} | {e['name'][:110]} | {e['dur'] / 1e6:.2f} s |")
Q
  bazel shutdown
}
stock_side() {
  local t=$SECONDS
  git clone -q --depth 1 -b 3.50.1 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 3 flutter --version; echo "Flutter set up in $((SECONDS - t)) s"
  mkdir -p "$(dirname "$S")"; cp -r "$P" "$S"; cd "$S"; rm -rf bazel-* .bazelrc.user
  t=$SECONDS; last 5 flutter build apk --release; echo "stock flutter build apk --release (first, with downloads): $((SECONDS - t)) s" | say
  cp build/app/outputs/flutter-apk/app-release.apk "$O/stock-release.apk"
}
compare() {
  mkdir -p "$RUNNER_TEMP/x/stock" "$RUNNER_TEMP/x/bazel"
  (cd "$RUNNER_TEMP/x/stock" && unzip -q -o "$O/stock-release.apk" 'assets/flutter_assets/*')
  (cd "$RUNNER_TEMP/x/bazel" && unzip -q -o "$O/bazel-release.apk" 'assets/flutter_assets/*')
  python3 "$L/treecmp.py" "Android release APK assets/flutter_assets (3.50.1): stock against the rules" "$RUNNER_TEMP/x/stock/assets/flutter_assets" "$RUNNER_TEMP/x/bazel/assets/flutter_assets" --json "$O/cmp-android.json" | tee "$O/cmp-android.md"
  python3 - "$O/cmp-android.json" <<'Q' | say
import json, sys
r = json.load(open(sys.argv[1]))
print(f"| {r['title']} | same {r['same']} | only stock {r['only_stock']} | only rules {r['only_bazel']} | differ {r['differ']} | {json.dumps(r['manifest'])[:500]} |")
Q
  (cd "$RUNNER_TEMP/x" && find stock bazel -type f | sort | sed 's#^#file: #')
  echo "#### zip entries of assets/flutter_assets: stored or deflated (stock / rules)"
  python3 - "$O/stock-release.apk" "$O/bazel-release.apk" <<'Q'
import sys, zipfile
a, b = (zipfile.ZipFile(p) for p in sys.argv[1:3])
ia = {i.filename: i for i in a.infolist() if i.filename.startswith("assets/flutter_assets/")}
ib = {i.filename: i for i in b.infolist() if i.filename.startswith("assets/flutter_assets/")}
for k in sorted(set(ia) | set(ib)):
    x, y = ia.get(k), ib.get(k)
    f = lambda i: f"{i.compress_type}/{i.compress_size}" if i else "-"
    if not x or not y or x.compress_type != y.compress_type: print(f"| {k} | {f(x)} | {f(y)} |")
print("order of entries equal:", [k for k in ia] == [k for k in ib])
Q
}

smoke check
section bazel bazel_side
section stock stock_side
section compare compare bazel stock
finish
