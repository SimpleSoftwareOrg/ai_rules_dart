#!/usr/bin/env bash
# iOS plugins at scale, part B: the app of part A (20 plugins + lab_swift + lab_objc, swiftpm_model; its generated files
# are .optlab/p20gen) in release for a device (-c opt --ios_multi_cpus=arm64, app_device: stand-in profile, unsigned),
# clean by phase and per plugin, Dart and Swift edits; and stock `flutter build ios` (3.47.7) of the same app on the same
# runner: simulator debug (clean, Dart edit, Swift edit, no change) and release --no-codesign (clean, Dart edit).
# google_sign_in, firebase_analytics and sqflite are out (the swiftpm_model build refuses or fails them, part A); one
# job per side (.optlab/steps: rules or stock).
set -uo pipefail
export SMOKE_LIMIT=400 SECTION_LIMIT=1500
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" WS="$RUNNER_TEMP/w/ws" S="$RUNNER_TEMP/w/stock" G="$HEAD/.optlab/p20gen"
export FV=3.47.7 FL="$RUNNER_TEMP/flutter"
export PATH="$RUNNER_TEMP/flutter/bin:$PATH" CI=true FLUTTER_SUPPRESS_ANALYTICS=true
export STEPS="$(cat "$HEAD/.optlab/steps" 2> /dev/null || echo rules)" P20_DROP=google_sign_in,firebase_analytics,sqflite
mkdir -p "$W"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
since() { python3 -c "import time; print('%.2f' % (time.time() - $1))"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
FLAGS=(--repository_cache="$RUNNER_TEMP/rc" --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --verbose_failures --color=no --curses=no)
B() { (cd "$WS"; bazel --output_base="$RUNNER_TEMP/${OBN:-ob}" "$@"); }
REL=(-c opt --ios_multi_cpus=arm64 //:app_device)
build() { # LABEL ARGS...
  local label="$1" t0; shift; t0=$(now)
  B build "${FLAGS[@]}" "$@" --profile="$OUT/$label.json.gz" --execution_log_json_file="$W/x-$label.json" > "$OUT/$label.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/$label.log" | sed -n 1,30p; tail -100 "$OUT/$label.log"; return 1; }
  say "$label: $(since $t0) s; $(grep -E 'processes?:|Critical Path' "$OUT/$label.log" | tr '\n' ' ')"
  python3 "$L/prof.py" "$OUT/$label.json.gz" "$label" 25
}
stock() { # LABEL ARGS...
  local label="$1" t0; shift; t0=$(now)
  (cd "$S"; PERFORMANCE_MEASUREMENT_FILE="$OUT/$label.perf.json" flutter build "$@" -v) > "$OUT/$label.log" 2>&1 || { grep -nE 'error:|Error' "$OUT/$label.log" | sed -n 1,30p; tail -100 "$OUT/$label.log"; return 1; }
  say "$label: $(since $t0) s"; python3 "$L/perf.py" "$label" "$OUT/$label.perf.json" | tee -a "$GITHUB_STEP_SUMMARY"
  grep -E 'Running Xcode build|Xcode build done|Resolving Swift|Compiling, linking and signing' "$OUT/$label.log" | sed 's/^\[[^]]*\] *//' | cut -c1-160 | head -5 || true
}
smoke_fn() {
  python3 -m py_compile "$L"/*.py
  test -f "$G/swiftpm_model.json"
  git clone --quiet --depth 1 --branch "$FV" https://github.com/flutter/flutter.git "$FL"
  flutter config --no-analytics > /dev/null 2>&1 || true
  last 3 flutter --version
}
setup() {
  cp -R "$HEAD/rules_flutter/e2e/ios_spm_model" "$WS"; rm -rf "$WS"/bazel-*
  cp "$HEAD/rules_flutter/e2e/ios_pods/.bazelversion" "$WS/"
  python3 "$L/p20.py" setup "$WS" "$HEAD"
  cp "$G/pubspec.yaml" "$G/pubspec.lock" "$G/swiftpm_model.json" "$G/BUILD.bazel" "$WS/"
  python3 - "$G/MODULE.bazel" "$WS/MODULE.bazel" "$HEAD" <<'P'
import re, sys
g, out, head = sys.argv[1:]; t = open(g).read()
t = re.sub(r'path = "[^"]*/rules_dart"', 'path = "%s/rules_dart"' % head, t)
t = re.sub(r'path = "[^"]*/rules_flutter"', 'path = "%s/rules_flutter"' % head, t)
open(out, "w").write(t)
P
  cp "$G/main.dart" "$WS/lib/main.dart"
  python3 "$L/p20.py" device "$WS"
  cp "$G/Package.resolved" "$WS/ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved"
  cd "$WS"; last 3 flutter pub get
  B run "${FLAGS[@]}" //:swiftpm_pin -- --check > "$OUT/check.log" 2>&1 || { tail -40 "$OUT/check.log"; echo "pin --check failed (model from part A)"; }
  tail -3 "$OUT/check.log"
  rsync -a --exclude 'BUILD.bazel' --exclude 'MODULE.bazel*' --exclude '.bazel*' --exclude 'bazel-*' --exclude 'swiftpm_model.json' --exclude 'check_app.sh' --exclude 'e2e.yaml' --exclude 'actions_budget.txt' "$WS/" "$S/"
  B shutdown
}
rules_rel() {
  OBN=ob2  # a new output base (the setup's pin check used ob; Bazel's outputs are read-only, so no rm -rf)
  build rel-clean "${REL[@]}"
  python3 "$L/perplugin_ios.py" "$W/x-rel-clean.json" | tee "$OUT/perplugin-rel-clean.md"
  python3 "$L/execlog.py" "$W/x-rel-clean.json" | head -40
  build rel-none "${REL[@]}"
  local i
  for i in 1 2; do python3 "$L/p20.py" edit "$WS" dart "$i"; build rel-dart-$i "${REL[@]}"; done
  python3 "$L/p20.py" edit "$WS" swift 1; build rel-swift-1 "${REL[@]}"
  python3 "$L/p20.py" edit "$WS" objc 1; build rel-objc-1 "${REL[@]}"
  python3 "$L/editlog.py" clean="$W/x-rel-clean.json" none="$W/x-rel-none.json" dart1="$W/x-rel-dart-1.json" dart2="$W/x-rel-dart-2.json" swift1="$W/x-rel-swift-1.json" objc1="$W/x-rel-objc-1.json" | tail -n +45 | head -120
  rm -rf "$W/rules-rel"; mkdir -p "$W/rules-rel"; unzip -q "$(readlink -f "$WS/bazel-bin/app_device.ipa")" -d "$W/rules-rel"; du -sk "$W"/rules-rel/Payload/*.app
  python3 "$L/parts.py" "rules_rel=$(ls -d "$W"/rules-rel/Payload/*.app)" | tee "$OUT/parts-rules-rel.md" | head -70
  (cd "$W"/rules-rel/Payload/*.app && find . -type f -exec stat -f '%z %N' {} + | sort -k2) > "$OUT/files-rules-rel.txt"
}
rel_add() {
  OBN=ob2 # a plugin added: pubspec, pub get, Flutter's SwiftPM package and Xcode's resolution, the pin, the release build
  local t0 t1; t1=$(now); cd "$WS"
  python3 "$L/p20.py" add "$WS" sensors_plus any
  t0=$(now); last 3 flutter pub get; say "add sensors_plus: pub get $(since $t0) s"
  grep -A3 "^  sensors_plus:" pubspec.lock 2> /dev/null | grep version || true
  t0=$(now); last 3 flutter build ios --config-only --debug --simulator; say "add: flutter build ios --config-only $(since $t0) s"
  t0=$(now); last 3 xcodebuild -resolvePackageDependencies -workspace ios/Runner.xcworkspace -scheme Runner; say "add: xcodebuild -resolvePackageDependencies $(since $t0) s"
  python3 "$L/p20.py" unmodel "$WS"
  t0=$(now); B run "${FLAGS[@]}" //:swiftpm_pin > "$OUT/pin-add.log" 2>&1 || { tail -60 "$OUT/pin-add.log"; return 1; }
  say "add: pin $(since $t0) s; $(grep -E 'swiftpm_pin:' "$OUT/pin-add.log" | tail -2 | tr '\n' ' ')"
  python3 "$L/p20.py" model "$WS"
  build rel-add "${REL[@]}"
  say "add: all steps $(since $t1) s"
  python3 "$L/editlog.py" clean="$W/x-rel-clean.json" add="$W/x-rel-add.json" | tail -n +45 | head -50
}
stock_flow() {
  local i
  stock st-dbg-clean ios --simulator --debug
  for i in 1 2; do python3 "$L/p20.py" edit "$S" dart "$((i + 100))"; stock st-dbg-dart-$i ios --simulator --debug; done
  python3 "$L/p20.py" edit "$S" swift 101; stock st-dbg-swift ios --simulator --debug
  stock st-dbg-none ios --simulator --debug
  stock st-rel-clean ios --release --no-codesign
  python3 "$L/p20.py" edit "$S" dart 200; stock st-rel-dart ios --release --no-codesign
  du -sk "$S"/build/ios/iphoneos/Runner.app "$S"/build/ios/iphonesimulator/Runner.app || true
  python3 "$L/parts.py" "stock_rel=$S/build/ios/iphoneos/Runner.app" | tee "$OUT/parts-stock-rel.md" | head -70
  (cd "$S/build/ios/iphoneos/Runner.app" && find . -type f -exec stat -f '%z %N' {} + | sort -k2) > "$OUT/files-stock-rel.txt"
}
sizes() {
  python3 "$L/parts.py" "rules_rel=$(ls -d "$W"/rules-rel/Payload/*.app)" "stock_rel=$S/build/ios/iphoneos/Runner.app" | grep -v duplicate | tee "$OUT/sizes-rel.md" | head -90
}
smoke smoke_fn
section setup setup
case " $STEPS " in *" rules "*) section rules_rel rules_rel setup
  if [ "$SECONDS" -lt 1300 ]; then section rel_add rel_add rules_rel; else echo "rel_add left out: $SECONDS s used"; fi ;; esac
case " $STEPS " in *" stock "*) section stock_flow stock_flow setup ;; esac
finish
