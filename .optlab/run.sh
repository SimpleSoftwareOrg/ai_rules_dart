#!/usr/bin/env bash
# The flow "add a plugin" (url_launcher, an iOS and a macOS side) to e2e/hello_world, iOS simulator dbg and macOS dbg:
# what the rules fetch and rebuild, which spawns write what they wrote before, and stock `flutter build` for the same step.
set -euo pipefail
export SMOKE_LIMIT=400 SECTION_LIMIT=1100
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" WS="$RUNNER_TEMP/w/ws" S="$RUNNER_TEMP/w/stock" P="$RUNNER_TEMP/w/prep"
export FV=3.47.7 FL="$RUNNER_TEMP/flutter"
export PATH="$RUNNER_TEMP/flutter/bin:$PATH" CI=true FLUTTER_SUPPRESS_ANALYTICS=true GIT_CONFIG_COUNT=0
mkdir -p "$W"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
since() { python3 -c "import time; print('%.2f' % (time.time() - $1))"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
B() { (cd "$WS"; bazel --output_base="$RUNNER_TEMP/ob" build --repository_cache="$RUNNER_TEMP/rc" --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --verbose_failures --color=no --curses=no "$@"); }
IOS=(-c dbg --ios_multi_cpus=sim_arm64 //:hello_world_ios)
MAC=(-c dbg //:hello_world_macos)
build() { # LABEL ARGS...: timed, profile, execution log against the spawns seen so far
  local label="$1" t0; shift; t0=$(now)
  B "$@" --profile="$OUT/$label.json.gz" --execution_log_json_file="$W/x.json" > "$OUT/$label.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/$label.log" | sed -n 1,20p; tail -100 "$OUT/$label.log"; return 1; }
  say "$label: $(since $t0) s; $(grep -E 'processes?:|Critical Path' "$OUT/$label.log" | tr '\n' ' ')"
  python3 "$L/prof.py" "$OUT/$label.json.gz" "$label" 30; python3 "$L/fetched.py" "$OUT/$label.json.gz" "$label"
  python3 "$L/waste.py" "$W/state.json" "$W/x.json" "$label" | head -80; rm -f "$W/x.json"
}
stock() { # LABEL ARGS...
  local label="$1" t0; shift; t0=$(now)
  (cd "$S"; PERFORMANCE_MEASUREMENT_FILE="$OUT/$label.perf.json" flutter build "$@" -v) > "$OUT/$label.log" 2>&1 || { grep -nE 'error|Error' "$OUT/$label.log" | sed -n 1,30p; tail -100 "$OUT/$label.log"; return 1; }
  say "$label: $(since $t0) s"; python3 "$L/perf.py" "$label" "$OUT/$label.perf.json" | tee -a "$GITHUB_STEP_SUMMARY"
  grep -E 'pod install|Running pod|Resolving Swift Package|swift package|Running Xcode build|Xcode build done' "$OUT/$label.log" | cut -c1-200 | head -8 || true
}
smoke_fn() {
  python3 -m py_compile "$L"/*.py
  git clone --quiet --depth 1 --branch "$FV" https://github.com/flutter/flutter.git "$FL"
  flutter config --no-analytics > /dev/null 2>&1 || true
  flutter --version
}
setup() {
  local E="$HEAD/rules_flutter/e2e/hello_world"
  cp -R "$E" "$WS"
  python3 - "$WS/MODULE.bazel" "$HEAD" <<'P'
import sys
p, root = sys.argv[1:]; t = open(p).read()
a, b = 'path = "../.."', 'path = "../../../rules_dart"'
assert t.count(a) == 1 and t.count(b) == 1
open(p, "w").write(t.replace(b, 'path = "%s/rules_dart"' % root).replace(a, 'path = "%s/rules_flutter"' % root))
P
  # the lock step of the flow, done aside: `flutter pub add url_launcher` on a copy of the project
  rsync -a --exclude 'BUILD.bazel' --exclude 'MODULE.bazel*' --exclude '.bazel*' --exclude '*.bzl' "$E/" "$P/"
  (cd "$P"; flutter pub add url_launcher 2>&1 | tail -5)
  diff "$E/pubspec.lock" "$P/pubspec.lock" > "$OUT/lock.diff" || true; grep -E '^[<>]   [a-z_]+:$' "$OUT/lock.diff" | head -40; echo "lock diff lines: $(wc -l < "$OUT/lock.diff")"
  diff "$E/pubspec.yaml" "$P/pubspec.yaml" || true
  # stock's copy: the app as the rules build it (no path probes)
  rsync -a --exclude 'BUILD.bazel' --exclude 'MODULE.bazel*' --exclude '.bazel*' --exclude '*.bzl' "$E/" "$S/"
  python3 - "$S/pubspec.yaml" <<'P'
import re, sys
p = sys.argv[1]; t = open(p).read()
for n in ("path_probe", "path_probe_no_build", "unversioned_path"):
    t = re.sub(r"\n  %s:\n    path: %s\n" % (n, n), "\n", t)
open(p, "w").write(t)
P
  (cd "$S"; flutter precache --ios --macos 2>&1 | tail -2; flutter pub get 2>&1 | tail -2)
}
rules_before() {
  # bazel-bin follows the last build's configuration: keep each bundle right after its no-op build
  mkdir -p "$W/keep/ios" "$W/keep/mac"
  build ios-first "${IOS[@]}"; build mac-first "${MAC[@]}"
  build ios-none "${IOS[@]}"; unzip -q "$WS/bazel-bin/hello_world_ios.ipa" -d "$W/keep/ios"
  build mac-none "${MAC[@]}"; unzip -q "$WS/bazel-bin/hello_world_macos.zip" -d "$W/keep/mac"
}
add_plugin() {
  cp "$P/pubspec.yaml" "$P/pubspec.lock" "$WS/"
  python3 - "$WS/BUILD.bazel" <<'P'
import sys
p = sys.argv[1]; t = open(p).read()
a = '''    pubspec_srcs = _PUBSPEC_SRCS,
    deps = [
        "@deps//:cupertino_icons",
        "@deps//:flutter",
        "@deps//:flutter_localized_locales",
        "@deps//:platform_assets",
    ],'''
assert t.count(a) == 2, t.count(a)  # hello_world_app first, then hello_world_web: only the first changes
open(p, "w").write(t.replace(a, a.replace('"@deps//:platform_assets",', '"@deps//:platform_assets",\n        "@deps//:url_launcher",'), 1))
P
}
rules_after() { add_plugin; build ios-plugin "${IOS[@]}"; build mac-plugin "${MAC[@]}"; build ios-plugin-none "${IOS[@]}"; }
rules_check() { cd "$WS"; for f in bazel-bin/hello_world_ios.ipa bazel-bin/hello_world_macos.zip; do echo "== $f"; unzip -l "$f" | grep -iE 'url_launcher|GeneratedPluginRegistrant|PrivacyInfo' | head -10; done; }
sizes_dbg() { # the debug bundles of both sides, before the plugin: rules' copies were kept by rules_before
  python3 "$L/parts.py" "rules_ios_sim_dbg=$(ls -d "$W"/keep/ios/Payload/*.app)" "stock_ios_sim_dbg=$S/build/ios/iphonesimulator/Runner.app" | grep -v duplicate | tee "$OUT/sizes-ios-dbg.md"
  python3 "$L/parts.py" "rules_mac_dbg=$(ls -d "$W"/keep/mac/*.app)" "stock_mac_dbg=$(ls -d "$S"/build/macos/Build/Products/Debug/*.app | head -1)" | grep -v duplicate | tee "$OUT/sizes-mac-dbg.md"
}
stock_flow() {
  stock stock-ios-first ios --simulator --debug
  stock stock-mac-first macos --debug
  sizes_dbg || echo "sizes failed"
  (cd "$S"; flutter pub add url_launcher 2>&1 | tail -2)
  stock stock-ios-plugin ios --simulator --debug
  stock stock-mac-plugin macos --debug
  stock stock-ios-plugin-none ios --simulator --debug
}
smoke smoke_fn
section setup setup
section rules_before rules_before setup
section rules_after rules_after rules_before
section rules_check rules_check rules_after
section stock_flow stock_flow setup
finish
