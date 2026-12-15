#!/usr/bin/env bash
# L5 macos-sym (#478 lead): the Dart symbols of a macOS release app from the app's OWN configuration. Today (README) a user
# asks the flutter_application for `--output_groups=debug_info,obfuscation_map`, and Bazel builds it a second time in the
# top-level darwin_arm64-opt configuration beside the app's (P11: +6 s per Dart edit). Lab: an aspect (lab_sym.bzl) over the
# macos_application collects the same output groups from the flutter_application the app itself depends on.
# e2e/hello_world of $BASE (main), Flutter 3.47.7, one macos-26 runner. Checks: the aspect's .symbols/map against the README
# way's (bytes) and against the App that ships (UUID); no second FlutterAotMacho/FlutterKernelCompile in B's profile.
# Cost per Dart edit, rotating: C = app alone, A = app + application with output groups (README), B = app + aspect.
set -euo pipefail
export SMOKE_LIMIT=420 SECTION_LIMIT=1100
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" E="$BASE/rules_flutter/e2e/hello_world"
mkdir -p "$W" "$OUT"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
since() { python3 -c "import time; print('%.2f' % (time.time() - $1))"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
B() { (cd "$E"; bazel --output_base="$RUNNER_TEMP/ob" build --repository_cache="$RUNNER_TEMP/rc" --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --verbose_failures --color=no --curses=no "$@"); }
Q() { (cd "$E"; bazel --output_base="$RUNNER_TEMP/ob" "$@" --repository_cache="$RUNNER_TEMP/rc" --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --color=no --curses=no); }
APP=(-c opt //:hello_world_macos_obf)
README=(-c opt --output_groups=+debug_info,+obfuscation_map //:hello_world_macos_obf //:hello_world_app_obf)
ASPECT=(-c opt --aspects=//:lab_sym.bzl%lab_symbols --output_groups=+lab_symbols //:hello_world_macos_obf)

smoke_fn() {
  python3 -m py_compile "$L"/*.py
  cp "$L/lab_sym.bzl" "$E/lab_sym.bzl"
  cat >> "$E/BUILD.bazel" <<'EOF2'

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
EOF2
  Q build --nobuild "${ASPECT[@]}" 2>&1 | tail -5
}
rules() { # LABEL ARGS...: one bazel build, timed, with its summed action times from the profile
  local label="$1" t0; shift; t0=$(now)
  B "$@" --profile="$OUT/$label.json.gz" > "$OUT/$label.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/$label.log" | sed -n 1,20p; tail -60 "$OUT/$label.log"; return 1; }
  say "| $label | $(since $t0) | $(python3 - "$OUT/$label.json.gz" <<'P'
import collections, gzip, json, sys
m = collections.defaultdict(float); n = collections.Counter()
for x in json.load(gzip.open(sys.argv[1]))["traceEvents"]:
    if x.get("ph") == "X" and x.get("cat") == "action processing":
        k = x.get("args", {}).get("mnemonic", "?"); m[k] += x.get("dur", 0) / 1e6; n[k] += 1
print(", ".join(f"{k} {v:.2f} ({n[k]})" for k, v in sorted(m.items(), key=lambda i: -i[1])[:7]))
P
) |"
}
first() {
  say "| build | wall s | actions: summed s (count) |"; say "|---|---|---|"
  rules first-aspect "${ASPECT[@]}"
  grep -A12 'lab_symbols\|Target //:hello_world_macos_obf' "$OUT/first-aspect.log" | head -30 || true
}
uuid() { dwarfdump --uuid "$1" 2> /dev/null | sed 's/ (.*//; s/^UUID: //' | tr '\n' ' '; }
paths() { grep -E '^\s+bazel-(out|bin)/' "$1" | sed 's/^ *//' | grep -E "$2" || true; }
check() {
  cd "$E"
  B "${ASPECT[@]}" --show_result=50 > "$W/aspect.log" 2>&1; grep -A8 'up-to-date' "$W/aspect.log" | head -30
  rules readme-way "${README[@]}"
  B "${README[@]}" --show_result=50 > "$W/readme.log" 2>&1; grep -A8 'up-to-date' "$W/readme.log" | head -30
  say "#### the symbols of each way against the App that ships"
  local f z
  for f in $(paths "$W/aspect.log" '\.symbols$|obfuscation_map') $(paths "$W/readme.log" '\.symbols$|obfuscation_map'); do
    say "    $f $(stat -f %z "$f") B sha $(shasum -a 256 "$f" | cut -c1-12) UUID $(uuid "$f")"
  done
  z=$(paths "$W/aspect.log" 'hello_world_macos_obf\.zip$' | head -1); rm -rf "$W/x"; mkdir -p "$W/x"; unzip -q "$z" -d "$W/x"
  f=$(find "$W/x" -path '*App.framework/Versions/A/App' -type f | head -1)
  say "    shipped App ($z) $(stat -f %z "$f") B UUID $(uuid "$f")"
}
edits() {
  local i
  say "| build | wall s | actions: summed s (count) |"; say "|---|---|---|"
  for i in 1 2 3 4; do
    python3 "$L/edit.py" "$E" dart; rules "C-app-only-$i" "${APP[@]}"
    python3 "$L/edit.py" "$E" dart; rules "A-readme-$i" "${README[@]}"
    python3 "$L/edit.py" "$E" dart; rules "B-aspect-$i" "${ASPECT[@]}"
  done
}
smoke smoke_fn
section first first
section check check first
section edits edits first
finish
