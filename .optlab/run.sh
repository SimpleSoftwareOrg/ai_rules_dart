#!/usr/bin/env bash
# macOS with a few plugins: e2e/hello_world plus url_launcher, path_provider, shared_preferences, package_info_plus,
# device_info_plus (`flutter pub add`, one deps line each), no dependency mode (none of them reaches a remote package).
# Rules: clean debug macOS build by phase and per plugin, no-op, Dart edits, a runner Swift edit; clean release, Dart edit.
# Stock `flutter build macos` (3.47.7) for the same app and steps on the same runner.
set -uo pipefail
export SMOKE_LIMIT=400 SECTION_LIMIT=1100
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" WS="$RUNNER_TEMP/w/ws" S="$RUNNER_TEMP/w/stock" P="$RUNNER_TEMP/w/prep"
export FV=3.47.7 FL="$RUNNER_TEMP/flutter"
export PATH="$RUNNER_TEMP/flutter/bin:$PATH" CI=true FLUTTER_SUPPRESS_ANALYTICS=true
mkdir -p "$W"
PLUGINS="url_launcher path_provider shared_preferences package_info_plus device_info_plus"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
since() { python3 -c "import time; print('%.2f' % (time.time() - $1))"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
B() { (cd "$WS"; bazel --output_base="$RUNNER_TEMP/ob" build --repository_cache="$RUNNER_TEMP/rc" --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --verbose_failures --color=no --curses=no "$@"); }
DBG=(-c dbg //:hello_world_macos)
REL=(-c opt //:hello_world_macos)
build() { # LABEL ARGS...
  local label="$1" t0; shift; t0=$(now)
  B "$@" --profile="$OUT/$label.json.gz" --execution_log_json_file="$W/x-$label.json" > "$OUT/$label.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/$label.log" | sed -n 1,20p; tail -100 "$OUT/$label.log"; return 1; }
  say "$label: $(since $t0) s; $(grep -E 'processes?:|Critical Path' "$OUT/$label.log" | tr '\n' ' ')"
  python3 "$L/prof.py" "$OUT/$label.json.gz" "$label" 20
}
stock() { # LABEL ARGS...
  local label="$1" t0; shift; t0=$(now)
  (cd "$S"; PERFORMANCE_MEASUREMENT_FILE="$OUT/$label.perf.json" flutter build "$@" -v) > "$OUT/$label.log" 2>&1 || { grep -nE 'error|Error' "$OUT/$label.log" | sed -n 1,30p; tail -100 "$OUT/$label.log"; return 1; }
  say "$label: $(since $t0) s"; python3 "$L/perf.py" "$label" "$OUT/$label.perf.json" | tee -a "$GITHUB_STEP_SUMMARY"
}
smoke_fn() {
  python3 -m py_compile "$L"/*.py
  git clone --quiet --depth 1 --branch "$FV" https://github.com/flutter/flutter.git "$FL"
  flutter config --no-analytics > /dev/null 2>&1 || true
  last 3 flutter --version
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
  rsync -a --exclude 'BUILD.bazel' --exclude 'MODULE.bazel*' --exclude '.bazel*' --exclude '*.bzl' "$E/" "$P/"
  (cd "$P"; flutter pub add $PLUGINS 2>&1 | tail -3)
  cp "$P/pubspec.yaml" "$P/pubspec.lock" "$WS/"
  python3 - "$WS/BUILD.bazel" $PLUGINS <<'P'
import sys
p = sys.argv[1]; names = sys.argv[2:]; t = open(p).read()
a = '''    pubspec_srcs = _PUBSPEC_SRCS,
    deps = [
        "@deps//:cupertino_icons",
        "@deps//:flutter",
        "@deps//:flutter_localized_locales",
        "@deps//:platform_assets",
    ],'''
assert t.count(a) == 2, t.count(a)
b = a.replace('"@deps//:platform_assets",', '"@deps//:platform_assets",' + "".join('\n        "@deps//:%s",' % n for n in names))
open(p, "w").write(t.replace(a, b, 1))
P
  grep -E '^  (url_launcher|path_provider|shared_preferences|package_info_plus|device_info_plus)[a-z_]*:$' -A6 "$WS/pubspec.lock" | grep -E '^  [a-z]|version' | paste - - | head -20
  rsync -a --exclude 'BUILD.bazel' --exclude 'MODULE.bazel*' --exclude '.bazel*' --exclude '*.bzl' "$WS/" "$S/"
  python3 - "$S/pubspec.yaml" <<'P'
import re, sys
p = sys.argv[1]; t = open(p).read()
for n in ("path_probe", "path_probe_no_build", "unversioned_path"):
    t = re.sub(r"\n  %s:\n    path: %s\n" % (n, n), "\n", t)
open(p, "w").write(t)
P
  (cd "$S"; flutter precache --macos 2>&1 | tail -1; flutter pub get 2>&1 | tail -2)
}
rules_dbg() {
  build mac-dbg-clean "${DBG[@]}"
  python3 "$L/perplugin_ios.py" "$W/x-mac-dbg-clean.json" | tee "$OUT/perplugin-mac-dbg.md" | head -50
  build mac-dbg-none "${DBG[@]}"
  local i
  for i in 1 2; do python3 "$L/edit.py" "$WS" dart; build mac-dbg-dart-$i "${DBG[@]}"; done
  python3 "$L/edit.py" "$WS" swift_macos; build mac-dbg-swift "${DBG[@]}"
  python3 "$L/editlog.py" clean="$W/x-mac-dbg-clean.json" none="$W/x-mac-dbg-none.json" dart1="$W/x-mac-dbg-dart-1.json" dart2="$W/x-mac-dbg-dart-2.json" swift="$W/x-mac-dbg-swift.json" | tail -n +45 | head -90
  mkdir -p "$W/keep"; rm -rf "$W/keep/dbg"; mkdir "$W/keep/dbg"; unzip -q "$WS/bazel-bin/hello_world_macos.zip" -d "$W/keep/dbg"
  find "$W/keep/dbg" -maxdepth 4 | grep -iE 'Frameworks/[^/]+$|PlugIns' | head -30 || true
}
rules_rel() {
  build mac-rel-clean "${REL[@]}"
  python3 "$L/perplugin_ios.py" "$W/x-mac-rel-clean.json" | head -40
  local i
  for i in 1 2; do python3 "$L/edit.py" "$WS" dart; build mac-rel-dart-$i "${REL[@]}"; done
  rm -rf "$W/keep/rel"; mkdir -p "$W/keep/rel"; unzip -q "$WS/bazel-bin/hello_world_macos.zip" -d "$W/keep/rel"
}
stock_flow() {
  stock stock-mac-dbg-first macos --debug
  local i
  for i in 1 2; do python3 "$L/edit.py" "$S" dart; stock stock-mac-dbg-dart-$i macos --debug; done
  python3 "$L/edit.py" "$S" swift_macos; stock stock-mac-dbg-swift macos --debug
  stock stock-mac-dbg-none macos --debug
  stock stock-mac-rel-first macos --release
  python3 "$L/edit.py" "$S" dart; stock stock-mac-rel-dart macos --release
}
sizes() {
  python3 "$L/parts.py" "rules_dbg=$(ls -d "$W"/keep/dbg/*.app)" "stock_dbg=$(ls -d "$S"/build/macos/Build/Products/Debug/*.app | head -1)" | grep -v duplicate | tee "$OUT/sizes-mac-dbg.md" | head -60
  python3 "$L/parts.py" "rules_rel=$(ls -d "$W"/keep/rel/*.app)" "stock_rel=$(ls -d "$S"/build/macos/Build/Products/Release/*.app | head -1)" | grep -v duplicate | tee "$OUT/sizes-mac-rel.md" | head -60
}
gsi_stock() { # does stock build google_sign_in 7 for iOS (googlesignin-ios 10 -> app-check 12), which the swiftpm_model build refuses?
  local t0; cd "$W"; last 2 flutter create --platforms=ios --project-name gsi gsi; cd gsi
  last 2 flutter pub add google_sign_in sqflite firebase_analytics firebase_core
  grep -A5 -E '^  (google_sign_in(_ios)?|sqflite_darwin|firebase_analytics):$' pubspec.lock | grep -E '^  [a-z]|version' || true
  t0=$(now); flutter build ios --simulator --debug > "$OUT/gsi-stock.log" 2>&1; local rc=$?
  say "stock flutter build ios --simulator --debug, google_sign_in + sqflite + firebase_analytics: exit $rc, $(since $t0) s"
  [ "$rc" = 0 ] || { grep -nE 'error:|Error' "$OUT/gsi-stock.log" | head -20; tail -40 "$OUT/gsi-stock.log"; }
  find . -name Package.resolved | head -2; python3 -c "import json,glob; f=glob.glob('ios/**/Package.resolved', recursive=True)[0]; print(' '.join(p['identity'] + '@' + str(p['state'].get('version')) for p in json.load(open(f))['pins']))" || true
  ls build/ios/iphonesimulator/Runner.app/Frameworks 2>/dev/null | head; nm -gU build/ios/iphonesimulator/Runner.app/Runner.debug.dylib 2>/dev/null | grep -c -i appcheck || true
  # how Xcode compiles SqfliteCursor.m (its header uses NSObject with no import; the rules' compile fails on it)
  xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner -sdk iphonesimulator -configuration Debug -dry-run build > "$OUT/gsi-dry.log" 2>&1 || true
  grep -A8 -E '^CompileC .*SqfliteCursor\.m' "$OUT/gsi-dry.log" | tr ' ' '\n' | grep -E '^-include|\.pch$|^-fmodules|^-fmodule-name|^-fobjc-arc$|prefix|^-x$|^objective-c$|^-D' | sort | uniq -c | head -30 || true
  grep -c '^CompileC' "$OUT/gsi-dry.log" || true
  return $rc
}
smoke smoke_fn
section gsi_stock gsi_stock
section setup setup
section rules_dbg rules_dbg setup
section rules_rel rules_rel setup
section stock_flow stock_flow setup
section sizes sizes rules_dbg rules_rel stock_flow
finish
