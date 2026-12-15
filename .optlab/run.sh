#!/usr/bin/env bash
# L5 relopts-android: `obfuscate` + `split_debug_info` on Android against stock `flutter build apk|appbundle --release
# --obfuscate --split-debug-info`, e2e/android_template (Flutter 3.50.1), main's rules ($BASE): libapp.so per ABI in the APK and
# the AAB, the .symbols per ABI, the obfuscation map, BUNDLE-METADATA; gen_snapshot time with and without the options.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
source "$L/setup.sh"
sudo fallocate -l 8G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=900
T="$BASE/rules_flutter/e2e/android_template"; S="$RUNNER_TEMP/stock/android_template"; F="$RUNNER_TEMP/flutter"
export PATH="$F/bin:$PATH"
say() { tee -a "$GITHUB_STEP_SUMMARY"; }

check() {
  for f in zipcmp elfcmp prof; do python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$L/$f.py"; done
  cat >> "$T/BUILD.bazel" <<'B'

# lab: the release app with `flutter build ... --obfuscate --split-debug-info`.
flutter_application(
    name = "app_obf",
    package_name = "android_template",
    main = "lib/main.dart",
    obfuscate = True,
    split_debug_info = True,
    deps = [":lib"],
)

flutter_android_app(
    name = "android_obf",
    application = ":app_obf",
    variant = "release",
)
B
  cd "$T"; last 3 bazel build --nobuild -c opt //:android_release_apk //:android_obf_apk //:android_obf_bundle //:android_obf_debug_info //:android_obf_obfuscation_map
}
bazel_side() {
  cd "$T"; local t=$SECONDS
  last 5 bazel build -c opt --profile="$O/bazel.json.gz" //:android_release_apk //:android_obf_apk //:android_obf_bundle //:android_obf_debug_info //:android_obf_obfuscation_map
  echo "Bazel release APK + obf APK + obf AAB (clean, with fetches): $((SECONDS - t)) s" | say
  python3 "$L/prof.py" "$O/bazel.json.gz" --top 30
  python3 - "$O/bazel.json.gz" <<'Q' | say
import gzip, json, sys
for e in json.load(gzip.open(sys.argv[1]))["traceEvents"]:
    if e.get("ph") == "X" and (e.get("args") or {}).get("mnemonic") in ("FlutterAotElf", "FlutterKernelCompile"):
        print(f"| {e['args']['mnemonic']} | {e['name'][:110]} | {e['dur'] / 1e6:.2f} s |")
Q
  local f
  for f in android_release_apk android_obf_apk android_obf_bundle; do cp "$(bazel cquery -c opt --output=files //:$f 2> /dev/null | grep -E '\.(apk|aab)$' | head -1)" "$O/bazel-$f.${f##*_}" 2> /dev/null || cp "$(bazel cquery -c opt --output=files //:$f 2> /dev/null | head -1)" "$O/bazel-$f.${f##*_}"; done
  mv "$O/bazel-android_obf_bundle.bundle" "$O/bazel-android_obf.aab" 2> /dev/null || true
  mkdir -p "$O/bazel-sym"; for f in android_obf_debug_info android_obf_obfuscation_map; do bazel cquery -c opt --output=files //:$f 2> /dev/null | while read -r x; do cp --no-preserve=mode "$x" "$O/bazel-sym/$(echo "$x" | sed 's#^bazel-out/[^/]*/bin/##; s#/#_#g')"; done; done
  ls -la "$O" "$O/bazel-sym"
  bazel shutdown
}
stock_side() {
  local t=$SECONDS
  git clone -q --depth 1 -b 3.50.1 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 3 flutter --version; echo "Flutter set up in $((SECONDS - t)) s"
  local g; for g in "$F"/bin/cache/artifacts/engine/android-*-release/*/gen_snapshot; do echo "gen_snapshot: $g"; done
  mkdir -p "$(dirname "$S")"; cp -r "$T" "$S"; cd "$S"; rm -rf bazel-* .bazelrc.user
  t=$SECONDS; last 5 flutter build apk --release; echo "stock flutter build apk --release (first, with downloads): $((SECONDS - t)) s" | say
  cp build/app/outputs/flutter-apk/app-release.apk "$O/stock-release.apk"
  t=$SECONDS; last 5 flutter build apk --release -v --obfuscate --split-debug-info=build/sym-apk > "$O/stock-obf-apk.log" 2>&1; echo "stock apk --obfuscate --split-debug-info: $((SECONDS - t)) s" | say
  cp build/app/outputs/flutter-apk/app-release.apk "$O/stock-obf.apk"
  t=$SECONDS; last 5 flutter build appbundle --release --obfuscate --split-debug-info=build/sym-aab --extra-gen-snapshot-options=--save-obfuscation-map=build/obf-map.json; echo "stock appbundle --obfuscate --split-debug-info (+ map): $((SECONDS - t)) s" | say
  cp build/app/outputs/bundle/release/app-release.aab "$O/stock-obf.aab"
  mkdir -p "$O/stock-sym"; cp build/sym-aab/* build/obf-map.json "$O/stock-sym/" || true
  ls -la build/sym-apk build/sym-aab "$O/stock-sym"
  grep -E "gen_snapshot|Building|aot" "$O/stock-obf-apk.log" | grep -v "^\[ *\+[0-9]* ms\] *$" | cut -c1-400 | head -20 || true
}
compare() {
  python3 "$L/zipcmp.py" "bazel=$O/bazel-android_obf_apk.apk" "stock=$O/stock-obf.apk" | head -60
  python3 "$L/elfcmp.py" "bazel=$O/bazel-android_obf_apk.apk" "stock=$O/stock-obf.apk" lib/arm64-v8a/libapp.so lib/armeabi-v7a/libapp.so lib/x86_64/libapp.so
  python3 "$L/elfcmp.py" "bazel=$O/bazel-android_release_apk.apk" "stock=$O/stock-release.apk" lib/arm64-v8a/libapp.so
  python3 "$L/zipcmp.py" "bazel=$O/bazel-android_obf.aab" "stock=$O/stock-obf.aab" | head -60
  python3 "$L/elfcmp.py" "bazel=$O/bazel-android_obf.aab" "stock=$O/stock-obf.aab" base/lib/arm64-v8a/libapp.so
  unzip -l "$O/stock-obf.aab" | grep -i "BUNDLE-METADATA" | sed "s|^|stock: |" || true
  unzip -l "$O/bazel-android_obf.aab" | grep -i "BUNDLE-METADATA" | sed "s|^|bazel: |" || true
  echo "#### symbols and maps" | say
  (cd "$O" && for f in bazel-sym/* stock-sym/*; do echo "| $f | $(stat -c %s "$f") B |"; done) | say
  python3 - "$O" <<'Q' | say
import glob, json, sys
for f in sorted(glob.glob(sys.argv[1] + "/*-sym/*.json")):
    m = json.load(open(f)); print(f"| {f.split('/')[-2]}/{f.split('/')[-1]} | {len(m)} entries | first {m[:4]} |")
Q
  echo "#### libapp.so per ABI, the APKs (bytes as stored / raw)" | say
  python3 - "$O" <<'Q' | say
import sys, zipfile
O = sys.argv[1]
print("| entry | bazel release | stock release | bazel obf | stock obf |\n|---|---|---|---|---|")
z = {k: zipfile.ZipFile(f"{O}/{k}") for k in ("bazel-android_release_apk.apk", "stock-release.apk", "bazel-android_obf_apk.apk", "stock-obf.apk")}
for abi in ("arm64-v8a", "armeabi-v7a", "x86_64"):
    e = f"lib/{abi}/libapp.so"; row = []
    for k, zz in z.items():
        try: i = zz.getinfo(e); row.append(f"{i.file_size:,}")
        except KeyError: row.append("-")
    print(f"| {e} | " + " | ".join(row) + " |")
Q
}

smoke check
section bazel bazel_side
section stock stock_side
section compare compare bazel stock
finish
