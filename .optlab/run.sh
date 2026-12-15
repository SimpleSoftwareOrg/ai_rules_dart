#!/usr/bin/env bash
# L5 macos-obf: `obfuscate` + `split_debug_info` on a macOS release app against `flutter build macos --release --obfuscate
# --split-debug-info` (Flutter 3.47.7, e2e/hello_world of $BASE = main, one macos-26 runner). Are the symbol files named and
# placed as stock does (Android: #872), one per architecture? Sizes of App, .symbols, map; gen_snapshot argv on both sides;
# Dart edit -> build time, plain release against obf+sdi on each side (stock builds x86_64 + arm64, the rules arm64 only);
# round 2: does the symbols file a user gets (the application target, top level) belong to the App that ships (UUIDs)?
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
  stock stock-obf-first --obfuscate --split-debug-info="$S/sdi"
}
APP=(-c opt //:hello_world_macos_obf)
SYM=(-c opt --output_groups=+debug_info,+obfuscation_map //:hello_world_app_obf)
rules_first() {
  say "| side | build | wall s | actions (summed s) |"; say "|---|---|---|---|"
  rules rules-first-app "${APP[@]}"
  rules rules-then-symbols "${SYM[@]}"
  (cd "$E"; ls -la bazel-bin | grep -i hello_world_macos_obf || true)
}
uuid() { dwarfdump --uuid "$1" 2> /dev/null | sed 's/ (.*//; s/^UUID: //' | tr '\n' ' '; }
files() {
  local f d
  echo "#### the shipped App against the symbols: UUIDs (dwarfdump --uuid), bytes" | tee -a "$GITHUB_STEP_SUMMARY"
  f=$(find "$S/build/macos/Build/Products/Release" -path '*App.framework/Versions/A/App' -type f | head -1)
  echo "    stock App (universal) $(stat -f %z "$f") B: $(uuid "$f")" | tee -a "$GITHUB_STEP_SUMMARY"
  for d in "$S"/sdi/*.symbols; do echo "    stock $(basename "$d") $(stat -f %z "$d") B: $(uuid "$d")"; done | tee -a "$GITHUB_STEP_SUMMARY"
  cd "$E"; rm -rf "$W/rules-mac"; mkdir -p "$W/rules-mac"
  for d in bazel-bin/hello_world_macos_obf.zip bazel-bin/hello_world_macos_obf.app bazel-bin/hello_world_macos_obf_archive-root; do [ -e "$d" ] && echo "rules app output: $d"; done || true
  [ ! -f bazel-bin/hello_world_macos_obf.zip ] || unzip -q bazel-bin/hello_world_macos_obf.zip -d "$W/rules-mac"
  find -L "$W/rules-mac" bazel-bin/ -maxdepth 6 -path '*App.framework/Versions/A/App' -type f 2> /dev/null | head -3 | while read -r f; do
    echo "    rules shipped App ${f#$W/} $(stat -f %z "$f") B, $(lipo -info "$f" 2>&1 | sed 's/.*: //'), nm symbols $(nm "$f" 2> /dev/null | wc -l | tr -d ' '): $(uuid "$f")"; done | tee -a "$GITHUB_STEP_SUMMARY" || true
  find -L bazel-out -name 'hello_world_app_obf.dylib' -o -name 'hello_world_app_obf.symbols' -o -name 'hello_world_app_obf.obfuscation_map.json' 2> /dev/null | sort | while read -r f; do
    echo "    $f $(stat -f %z "$f") B $(shasum -a 256 "$f" | cut -c1-16) $(uuid "$f")"; done | tee -a "$GITHUB_STEP_SUMMARY" || true
  f=$(find "$S/build/macos/Build/Products/Release" -path '*App.framework/Versions/A/App' -type f | head -1)
  lipo -thin arm64 "$f" -output "$W/stock-arm64-App"; echo "    stock arm64 slice $(stat -f %z "$W/stock-arm64-App") B, nm symbols $(nm "$W/stock-arm64-App" 2> /dev/null | wc -l | tr -d ' ')" | tee -a "$GITHUB_STEP_SUMMARY"
  echo "#### rules gen_snapshot command" | tee -a "$GITHUB_STEP_SUMMARY"
  (Q aquery -c opt 'mnemonic("FlutterAotMacho", //:hello_world_macos_obf)' --output=text 2> /dev/null) | grep -vE '^\s*$' | sed -n '/Command Line/,/^  [A-Z#]/p' | cut -c1-300 | head -30 | tee -a "$GITHUB_STEP_SUMMARY" || true
}
edits() {
  local i
  for i in 1 2 3; do
    python3 "$L/edit.py" "$E" dart; rules "plain-app-edit-$i" -c opt //:hello_world_macos
    python3 "$L/edit.py" "$E" dart; rules "obf-app-edit-$i" "${APP[@]}"
    python3 "$L/edit.py" "$E" dart; rules "obf-app-and-symbols-edit-$i" -c opt --output_groups=+debug_info,+obfuscation_map //:hello_world_macos_obf //:hello_world_app_obf
  done
}
smoke smoke_fn
section stock_setup stock_setup
section stock_first stock_first stock_setup
section rules_first rules_first
section files files stock_first rules_first
section edits edits rules_first
finish
