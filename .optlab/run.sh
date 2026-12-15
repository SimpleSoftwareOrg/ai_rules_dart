#!/usr/bin/env bash
# iOS plugins at scale, part A: an app with 20 real plugins and two local ones (Swift, Objective-C), made from
# e2e/ios_spm_model in the default swiftpm_model mode on Flutter 3.47.7: pub get, Xcode's package resolution, the pin;
# then the rules' clean debug simulator build by phase and per plugin, no-op, Dart edits, Swift and Objective-C edits
# in the local plugins, one plugin added (pin + build). The generated files go to the artifact (gen/) for part B
# (release, stock `flutter build ios`).
set -uo pipefail
export SMOKE_LIMIT=400 SECTION_LIMIT=1500
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" WS="$RUNNER_TEMP/w/ws"
export FV=3.47.7 FL="$RUNNER_TEMP/flutter"
# google_sign_in 7 (google_sign_in_ios 6.4.1 -> googlesignin-ios 10.1.0 -> app-check 12.1.0) is refused by the build:
# "target AppCheckCore uses C-family settings on a Swift target" (run 49497268117); the app goes without it
# firebase_analytics 13: its own Package.swift picks the product from the environment (`analyticsProduct`), which the
# build's manifest reader refuses (run 49500029496); any other refusal is found by a keep-going analysis and dropped too
# sqflite 2.4 (sqflite_darwin 2.4.6): SqfliteCursor.m fails to compile, "cannot find interface declaration for
# NSObject" (SqfliteCursor.h has no Foundation import; run 49502616463)
export P20_DROP=google_sign_in,firebase_analytics,sqflite
export PATH="$RUNNER_TEMP/flutter/bin:$PATH" CI=true FLUTTER_SUPPRESS_ANALYTICS=true
mkdir -p "$W" "$OUT/gen"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
since() { python3 -c "import time; print('%.2f' % (time.time() - $1))"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
FLAGS=(--repository_cache="$RUNNER_TEMP/rc" --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --verbose_failures --color=no --curses=no)
OB="$RUNNER_TEMP/ob2"
B() { (cd "$WS"; bazel --output_base="$OB" "$@"); }
DBG=(-c dbg --ios_multi_cpus=sim_arm64 //:app)
build() { # LABEL ARGS...: timed bazel build, profile, execution log
  local label="$1" t0; shift; t0=$(now)
  B build "${FLAGS[@]}" "$@" --profile="$OUT/$label.json.gz" --execution_log_json_file="$W/x-$label.json" > "$OUT/$label.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/$label.log" | sed -n 1,30p; tail -100 "$OUT/$label.log"; return 1; }
  say "$label: $(since $t0) s; $(grep -E 'processes?:|Critical Path' "$OUT/$label.log" | tr '\n' ' ')"
  python3 "$L/prof.py" "$OUT/$label.json.gz" "$label" 25
}

smoke_fn() {
  python3 -m py_compile "$L"/*.py
  git clone --quiet --depth 1 --branch "$FV" https://github.com/flutter/flutter.git "$FL"
  flutter config --no-analytics > /dev/null 2>&1 || true
  last 3 flutter --version
}

gen() {
  local t0
  cp -R "$HEAD/rules_flutter/e2e/ios_spm_model" "$WS"; rm -rf "$WS"/bazel-*; cp "$HEAD/rules_flutter/e2e/ios_pods/.bazelversion" "$WS/"
  python3 "$L/p20.py" setup "$WS" "$HEAD"
  rm -f "$WS"/ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved "$WS"/ios/Runner.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
  cd "$WS"
  t0=$(now); last 15 flutter pub get; say "pub get: $(since $t0) s"
  python3 -c "import json; d = json.load(open('.flutter-plugins-dependencies')); print('ios plugins:', len(d['plugins']['ios']), ' '.join(p['name'] for p in d['plugins']['ios']))"
  ls ios/Flutter/ephemeral/Packages/ || true
  t0=$(now); last 5 flutter build ios --config-only --debug --simulator; say "config-only: $(since $t0) s"
  t0=$(now); last 40 xcodebuild -resolvePackageDependencies -workspace ios/Runner.xcworkspace -scheme Runner; say "xcodebuild -resolvePackageDependencies: $(since $t0) s"
  ls -la ios/Runner.xcworkspace/xcshareddata/swiftpm/
  python3 -c "import json; d = json.load(open('ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved')); print('resolved packages:', len(d['pins']), ' '.join(p['identity'] + '@' + str(p['state'].get('version')) for p in d['pins']))"
  t0=$(now); (cd "$WS"; bazel --output_base="$RUNNER_TEMP/ob1" run "${FLAGS[@]}" //:swiftpm_pin) > "$OUT/pin.log" 2>&1 || { tail -100 "$OUT/pin.log"; return 1; }
  say "pin (first, tool built): $(since $t0) s; $(grep -E 'swiftpm_pin:' "$OUT/pin.log" | tail -2 | tr '\n' ' ')"
  python3 "$L/p20.py" model "$WS"
  python3 -c "import json; d = json.load(open('swiftpm_model.json')); print('model:', list(d)[:12]); print({k: len(v) for k, v in d.items() if isinstance(v, (dict, list))})"
  ls -la swiftpm_model.json
  cp -R pubspec.yaml pubspec.lock swiftpm_model.json MODULE.bazel BUILD.bazel lib packages "$OUT/gen/"
  cp ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved "$OUT/gen/"
  t0=$(now); (cd "$WS"; bazel --output_base="$RUNNER_TEMP/ob1" build "${FLAGS[@]}" --nobuild --keep_going "${DBG[@]}") > "$OUT/analysis.log" 2>&1
  say "analysis (ob1, after pin, keep going): $(since $t0) s; $(grep -E 'targets? configured|packages loaded' "$OUT/analysis.log" | tail -1)"
  grep -E 'cannot be built|no Bazel translation|which failed to fetch|^ERROR' "$OUT/analysis.log" | cut -c1-400 | head -20 || true
  local bad; bad=$(python3 "$L/p20.py" refused "$WS" "$OUT/analysis.log"); echo "refused plugins: ${bad:-none}"
  if [ -n "$bad" ]; then
    say "dropped from the app (refused by the build): $bad"; python3 "$L/p20.py" drop "$WS" "$bad"
    t0=$(now); (cd "$WS"; bazel --output_base="$RUNNER_TEMP/ob1" build "${FLAGS[@]}" --nobuild "${DBG[@]}") > "$OUT/analysis2.log" 2>&1 || { grep -nE 'ERROR' "$OUT/analysis2.log" | cut -c1-400 | head -20; return 1; }
    say "analysis again: $(since $t0) s"
  fi
  cp BUILD.bazel lib/main.dart "$OUT/gen/"
  (cd "$WS"; bazel --output_base="$RUNNER_TEMP/ob1" shutdown)
}

dbg_clean() {
  if ! build dbg-clean "${DBG[@]}"; then # find every plugin that fails, take them out, build the rest (no longer clean)
    B build "${FLAGS[@]}" --keep_going "${DBG[@]}" > "$OUT/dbg-clean-kg.log" 2>&1
    grep -E '^ERROR' "$OUT/dbg-clean-kg.log" | cut -c1-300 | head -20
    local bad; bad=$(python3 "$L/p20.py" refused "$WS" "$OUT/dbg-clean-kg.log"); say "failing plugins: ${bad:-none} (the clean build above failed; times below are not clean)"
    [ -n "$bad" ] || return 1
    python3 "$L/p20.py" drop "$WS" "$bad"; build dbg-clean "${DBG[@]}" || return 1
  fi
  python3 "$L/perplugin_ios.py" "$W/x-dbg-clean.json" | tee "$OUT/perplugin-dbg-clean.md"
  python3 "$L/execlog.py" "$W/x-dbg-clean.json" | head -45
  python3 "$L/fetched.py" "$OUT/dbg-clean.json.gz" dbg-clean | head -12
  cd "$WS"; ls -la bazel-bin/app.ipa; unzip -l bazel-bin/app.ipa | tail -1
  unzip -l bazel-bin/app.ipa | awk '{print $4}' | grep -E '\.bundle/$|Frameworks/[^/]+/$' | sort | head -60 || true
}

dbg_edits() {
  local i
  build dbg-none "${DBG[@]}"
  for i in 1 2; do python3 "$L/p20.py" edit "$WS" dart "$i"; build dbg-dart-$i "${DBG[@]}"; done
  for i in 1 2; do python3 "$L/p20.py" edit "$WS" swift "$i"; build dbg-swift-$i "${DBG[@]}"; done
  python3 "$L/p20.py" edit "$WS" swift_sig 1; build dbg-swiftsig-1 "${DBG[@]}"
  for i in 1 2; do python3 "$L/p20.py" edit "$WS" objc "$i"; build dbg-objc-$i "${DBG[@]}"; done
  python3 "$L/editlog.py" clean="$W/x-dbg-clean.json" none="$W/x-dbg-none.json" dart1="$W/x-dbg-dart-1.json" dart2="$W/x-dbg-dart-2.json" swift1="$W/x-dbg-swift-1.json" swift2="$W/x-dbg-swift-2.json" swiftsig="$W/x-dbg-swiftsig-1.json" objc1="$W/x-dbg-objc-1.json" objc2="$W/x-dbg-objc-2.json" | tail -n +45 | head -150
}

dbg_add() {
  local t0
  python3 "$L/p20.py" add "$WS" battery_plus any
  cd "$WS"; t0=$(now); last 3 flutter pub get; say "add battery_plus: pub get $(since $t0) s (not counted)"
  t0=$(now); B run "${FLAGS[@]}" //:swiftpm_pin > "$OUT/pin-add.log" 2>&1 || { tail -100 "$OUT/pin-add.log"; return 1; }
  say "add: pin $(since $t0) s; $(grep -E 'swiftpm_pin:' "$OUT/pin-add.log" | tail -2 | tr '\n' ' ')"
  build dbg-add "${DBG[@]}"
  python3 "$L/editlog.py" clean="$W/x-dbg-clean.json" add="$W/x-dbg-add.json" | tail -n +45 | head -60
  python3 "$L/perplugin_ios.py" "$W/x-dbg-add.json" | head -30
}

smoke smoke_fn
section gen gen
section dbg_clean dbg_clean gen
section dbg_edits dbg_edits dbg_clean
if [ "$SECONDS" -lt 1500 ]; then section dbg_add dbg_add dbg_clean; else echo "dbg_add left out: $SECONDS s used"; fi
finish
