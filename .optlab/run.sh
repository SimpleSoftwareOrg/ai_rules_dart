#!/usr/bin/env bash
# L5 macos-obf: `obfuscate` + `split_debug_info` on a macOS release app against `flutter build macos --release --obfuscate
# --split-debug-info` (Flutter 3.47.7, e2e/hello_world of $BASE = main, one macos-26 runner). Are the symbol files named and
# placed as stock does (Android: #872), one per architecture? Sizes of App, .symbols, map; gen_snapshot argv on both sides;
# Dart edit -> build time, plain release against obf+sdi on each side (stock builds x86_64 + arm64, the rules arm64 only);
# and what a universal build of the rules (--macos_cpus=arm64,x86_64) gives.
set -euo pipefail
export SMOKE_LIMIT=420 SECTION_LIMIT=1000
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" E="$BASE/rules_flutter/e2e/hello_world"
export FV=3.47.7 FL="$RUNNER_TEMP/flutter" S="$RUNNER_TEMP/w/stock"
export PATH="$RUNNER_TEMP/flutter/bin:$PATH" CI=true FLUTTER_SUPPRESS_ANALYTICS=true GIT_CONFIG_COUNT=0
mkdir -p "$W"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
since() { python3 -c "import time; print('%.2f' % (time.time() - $1))"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
DD=(--dart-define=E2E_FLAG=from_flag --dart-define=E2E_WINNER=flag)
B() { (cd "$E"; bazel --output_base="$RUNNER_TEMP/ob" build --repository_cache="$RUNNER_TEMP/rc" --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --verbose_failures --color=no --curses=no "$@"); }
Q() { (cd "$E"; bazel --output_base="$RUNNER_TEMP/ob" "$@" --repository_cache="$RUNNER_TEMP/rc" --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --color=no --curses=no); }
OBF=(--output_groups=+debug_info,+obfuscation_map //:hello_world_macos_obf //:hello_world_app_obf)

smoke_fn() {
  python3 -m py_compile "$L"/*.py
  cat >> "$E/BUILD.bazel" <<'EOF'

# optlab: the same application with obfuscation and split debug info, and its macOS app
flutter_application(
    name = "hello_world_app_obf",
    package_name = "hello_world",
    srcs = ["lib/common_widgets.dart"],
    main = "lib/main.dart",
    obfuscate = True,
    pub_packages = "@deps//packages",
    pubspec_srcs = _PUBSPEC_SRCS,
    split_debug_info = True,
    deps = [
        "@deps//:cupertino_icons",
        "@deps//:flutter",
        "@deps//:flutter_localized_locales",
        "@deps//:platform_assets",
    ],
)

flutter_macos_app(
    name = "hello_world_macos_obf",
    app_name = "Hello World",
    application = ":hello_world_app_obf",
    bundle_id = "com.example.helloworld",
    target_compatible_with = ["@platforms//os:macos"],
)
EOF
  git clone --quiet --depth 1 --branch "$FV" https://github.com/flutter/flutter.git "$FL"
  flutter config --no-analytics > /dev/null 2>&1 || true
  flutter --version
}
stock_setup() {
  rsync -a --exclude 'BUILD.bazel' --exclude 'MODULE.bazel*' --exclude '.bazel*' --exclude 'bazel-*' --exclude '*.bzl' "$E/" "$S/"
  python3 - "$S/pubspec.yaml" <<'P'
import re, sys
p = sys.argv[1]; t = open(p).read()
for n in ("path_probe", "path_probe_no_build", "unversioned_path"):
    t = re.sub(r"\n  %s:\n    path: %s\n" % (n, n), "\n", t)
open(p, "w").write(t)
P
  cd "$S"; flutter precache --macos 2>&1 | tail -3; flutter pub get 2>&1 | tail -3
}
stock() { # LABEL ARGS...: one `flutter build macos --release` in the stock copy, with assemble's per-target times
  local label="$1" t0; shift; t0=$(now)
  (cd "$S"; PERFORMANCE_MEASUREMENT_FILE="$OUT/$label.perf.json" flutter build macos --release "$@" "${DD[@]}" -v) > "$OUT/$label.log" 2>&1 || { grep -nE 'error|Error' "$OUT/$label.log" | sed -n 1,30p; tail -100 "$OUT/$label.log"; return 1; }
  say "| stock | $label | $(since $t0) | $(python3 "$L/perf.py" "$label" "$OUT/$label.perf.json" | grep -oE '(kernel_snapshot_program|compile_macos_framework|debug_macos_bundle_flutter_assets|release_macos_bundle_flutter_assets)[^;]*' | tr '\n' ' ') |"
}
rules() { # LABEL ARGS...: one bazel build, timed, with its AOT and kernel actions from the profile
  local label="$1" t0; shift; t0=$(now)
  B "$@" --profile="$OUT/$label.json.gz" > "$OUT/$label.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/$label.log" | sed -n 1,20p; tail -60 "$OUT/$label.log"; return 1; }
  say "| rules | $label | $(since $t0) | $(python3 - "$OUT/$label.json.gz" <<'P'
import collections, gzip, json, sys
m = collections.defaultdict(float)
for x in json.load(gzip.open(sys.argv[1]))["traceEvents"]:
    if x.get("ph") == "X" and x.get("cat") == "action processing": m[x.get("args", {}).get("mnemonic", "?")] += x.get("dur", 0) / 1e6
print(", ".join(f"{k} {v:.2f}" for k, v in sorted(m.items(), key=lambda i: -i[1])[:6]))
P
) |"
}
stock_first() {
  say "| side | build | wall s | main parts (s) |"; say "|---|---|---|---|"
  stock stock-plain-first
  stock stock-obf-first --obfuscate --split-debug-info="$S/sdi"
}
rules_first() {
  rules rules-first -c opt //:hello_world_macos "${OBF[@]}"
  echo "--- outputs of the debug_info / obfuscation_map groups (app target and macOS app target)"
  B -c opt --output_groups=debug_info,obfuscation_map //:hello_world_app_obf //:hello_world_macos_obf 2>&1 | grep -vE '^(INFO|Loading|Analyzing|Computing)' | tail -12 || true
}
edits() {
  local i
  for i in 1 2; do
    python3 "$L/edit.py" "$S" dart; stock "stock-plain-edit-$i"
    python3 "$L/edit.py" "$S" dart; stock "stock-obf-edit-$i" --obfuscate --split-debug-info="$S/sdi"
    python3 "$L/edit.py" "$E" dart; rules "rules-plain-edit-$i" -c opt //:hello_world_macos
    python3 "$L/edit.py" "$E" dart; rules "rules-obf-edit-$i" -c opt "${OBF[@]}"
  done
}
files() {
  echo "#### stock --split-debug-info directory (\$S/sdi) and dSYMs" | tee -a "$GITHUB_STEP_SUMMARY"
  ls -la "$S/sdi" | tee -a "$GITHUB_STEP_SUMMARY"
  for f in "$S"/sdi/*; do echo "    $(basename "$f"): $(file -b "$f" | cut -c1-100)"; done | tee -a "$GITHUB_STEP_SUMMARY"
  find "$S/build/macos" -name '*.dSYM' -maxdepth 6 | while read -r d; do echo "    dSYM $(du -sk "$d" | cut -f1) kB ${d#$S/}"; done | tee -a "$GITHUB_STEP_SUMMARY" || true
  find "$S/build" -name '*.symbols' -o -name '*obfuscation*' | sed "s#$S/##" | head || true
  local sa ra rz
  sa=$(find "$S/build/macos/Build/Products/Release" -path '*App.framework/Versions/A/App' -type f | head -1)
  echo "#### rules: debug_info / obfuscation_map outputs (cquery)" | tee -a "$GITHUB_STEP_SUMMARY"
  (cd "$E"; Q cquery -c opt --output_groups=debug_info,obfuscation_map --output=files //:hello_world_app_obf 2> /dev/null) | while read -r f; do echo "    $f $(stat -f %z "$E/$f") B, $(file -b "$E/$f" | cut -c1-80)"; done | tee -a "$GITHUB_STEP_SUMMARY" || true
  rz=$(cd "$E"; ls -d bazel-bin/hello_world_macos_obf.zip 2> /dev/null || true)
  rm -rf "$W/rules-mac"; mkdir -p "$W/rules-mac"; [ -z "$rz" ] || unzip -q "$E/$rz" -d "$W/rules-mac"
  ra=$(find "$W/rules-mac" -path '*App.framework/Versions/A/App' -type f | head -1)
  echo "#### App binary: stock (universal) against the rules" | tee -a "$GITHUB_STEP_SUMMARY"
  for f in "$sa" "$ra"; do [ -n "$f" ] || continue; echo "    ${f#$RUNNER_TEMP/}: $(stat -f %z "$f") B, $(lipo -info "$f" 2>&1 | sed 's/.*are: //; s/.*is architecture: //')"; done | tee -a "$GITHUB_STEP_SUMMARY"
  if [ -n "$sa" ]; then lipo -thin arm64 "$sa" -output "$W/stock-arm64-App" && echo "    stock arm64 slice: $(stat -f %z "$W/stock-arm64-App") B" | tee -a "$GITHUB_STEP_SUMMARY"; fi
  for f in "$W/stock-arm64-App" "$ra"; do [ -e "$f" ] || continue; echo "    $(basename "$f"): $(size -m "$f" 2> /dev/null | grep -E 'Section __(text|const)|Segment __(TEXT|DATA)' | tr -s ' ' | tr '\n' ';' | cut -c1-400)"; echo "      symbols: $(nm "$f" 2> /dev/null | wc -l | tr -d ' ')"; done | tee -a "$GITHUB_STEP_SUMMARY" || true
  echo "#### gen_snapshot command lines" | tee -a "$GITHUB_STEP_SUMMARY"
  grep -hE 'gen_snapshot' "$OUT/stock-obf-edit-2.log" | grep -v '^\[' | head -4 | cut -c1-2000 || true
  grep -hoE '(gen_snapshot_arm64|gen_snapshot_x64|gen_snapshot)[^"]*--[a-z].*' "$OUT/stock-obf-edit-2.log" | head -3 | cut -c1-2000 | sed 's#^#    stock: #' | tee -a "$GITHUB_STEP_SUMMARY" || true
  (cd "$E"; Q aquery -c opt 'mnemonic("FlutterAotMacho", //:hello_world_app_obf)' --output=text 2> /dev/null) | grep -E 'Command Line|  (exec|bazel-out|external)' | cut -c1-2500 | head -6 | sed 's#^#    rules: #' | tee -a "$GITHUB_STEP_SUMMARY" || true
}
universal() {
  echo "#### rules with --macos_cpus=arm64,x86_64" | tee -a "$GITHUB_STEP_SUMMARY"
  local rc=0; B -c opt --macos_cpus=arm64,x86_64 --output_groups=+debug_info,+obfuscation_map //:hello_world_macos_obf > "$OUT/universal.log" 2>&1 || rc=$?
  echo "build rc $rc" | tee -a "$GITHUB_STEP_SUMMARY"; [ $rc = 0 ] || { grep -nE 'ERROR|error' "$OUT/universal.log" | head -20 | tee -a "$GITHUB_STEP_SUMMARY"; tail -40 "$OUT/universal.log"; }
  grep -A8 'up-to-date' "$OUT/universal.log" | head -12 || true
  rm -rf "$W/rules-uni"; mkdir -p "$W/rules-uni"; (cd "$E"; [ ! -e bazel-bin/hello_world_macos_obf.zip ] || unzip -q bazel-bin/hello_world_macos_obf.zip -d "$W/rules-uni")
  find "$W/rules-uni" -path '*App.framework/Versions/A/App' -type f | while read -r f; do echo "    App: $(stat -f %z "$f") B, $(lipo -info "$f" 2>&1 | sed 's/.*: //')"; done | tee -a "$GITHUB_STEP_SUMMARY" || true
  find "$W/rules-uni" -path '*FlutterMacOS.framework/Versions/A/FlutterMacOS' -type f | while read -r f; do echo "    FlutterMacOS: $(lipo -info "$f" 2>&1 | sed 's/.*: //')"; done | tee -a "$GITHUB_STEP_SUMMARY" || true
  (cd "$E"; find -L bazel-out -name 'hello_world_app_obf*.symbols' -o -name 'hello_world_app_obf*.obfuscation_map.json' 2> /dev/null | while read -r f; do echo "    $f $(stat -f %z "$f") B"; done) | tee -a "$GITHUB_STEP_SUMMARY" || true
}
smoke smoke_fn
section stock_setup stock_setup
section stock_first stock_first stock_setup
section rules_first rules_first
section edits edits stock_first rules_first
section files files stock_first rules_first
late() { [ "$SECONDS" -lt 1450 ] || { echo "skipped: $SECONDS s gone"; return 1; }; }
section time_left late
section universal universal rules_first time_left
finish
