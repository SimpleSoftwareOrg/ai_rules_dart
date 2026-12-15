#!/usr/bin/env bash
# Stock `flutter build ios --release` / `flutter build macos --release` against the rules' release builds of
# e2e/hello_world on one runner: a Dart edit by part (assemble targets against Bazel actions), and the shipped bundle by part.
set -euo pipefail
export SMOKE_LIMIT=400 SECTION_LIMIT=1100
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" E="$HEAD/rules_flutter/e2e/hello_world"
export FV=3.47.7 FL="$RUNNER_TEMP/flutter" S="$RUNNER_TEMP/w/stock"
export PATH="$RUNNER_TEMP/flutter/bin:$PATH" CI=true FLUTTER_SUPPRESS_ANALYTICS=true GIT_CONFIG_COUNT=0
mkdir -p "$W"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
since() { python3 -c "import time; print('%.2f' % (time.time() - $1))"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
DD=(--dart-define=E2E_FLAG=from_flag --dart-define=E2E_WINNER=flag)
B() { (cd "$E"; bazel --output_base="$RUNNER_TEMP/ob" build --repository_cache="$RUNNER_TEMP/rc" --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --verbose_failures --color=no --curses=no "$@"); }
Q() { (cd "$E"; bazel --output_base="$RUNNER_TEMP/ob" aquery --repository_cache="$RUNNER_TEMP/rc" --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --color=no --curses=no "$@"); }
flow() { # LABEL EDIT FLAGS-AND-TARGET: the edit twice with a profile, once with an execution log
  local label="$1" edit="$2" i t0; shift 2
  for i in 1 2; do
    python3 "$L/edit.py" "$E" "$edit"; t0=$(now); B "$@" --profile="$OUT/$label-$i.json.gz" > "$OUT/$label-$i.log" 2>&1 || { tail -100 "$OUT/$label-$i.log"; return 1; }
    say "$label run $i: $(since $t0) s; $(grep -E 'processes?:|Critical Path' "$OUT/$label-$i.log" | tr '\n' ' ')"
  done
  python3 "$L/prof.py" "$OUT/$label-2.json.gz" "$label" 25
  python3 "$L/edit.py" "$E" "$edit"; t0=$(now); B "$@" --execution_log_json_file="$W/x.json" > "$OUT/$label-x.log" 2>&1 || { tail -100 "$OUT/$label-x.log"; return 1; }
  say "$label run 3 (exec log): $(since $t0) s"; python3 "$L/waste.py" "$W/state.json" "$W/x.json" "$label"; rm -f "$W/x.json"
}
first() { # LABEL FLAGS-AND-TARGET
  local label="$1" t0; shift; t0=$(now)
  B "$@" --execution_log_json_file="$W/x.json" --profile="$OUT/$label-first.json.gz" > "$OUT/$label-first.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/$label-first.log" | sed -n 1,20p; tail -100 "$OUT/$label-first.log"; return 1; }
  say "$label first build: $(since $t0) s; $(grep -E 'processes?:|Critical Path' "$OUT/$label-first.log" | tr '\n' ' ')"
  python3 "$L/prof.py" "$OUT/$label-first.json.gz" "$label first" 20; python3 "$L/waste.py" "$W/state.json" "$W/x.json" ""; rm -f "$W/x.json"
}
stock() { # LABEL ARGS...: one `flutter build` in the stock copy, with flutter assemble's per-target times
  local label="$1" t0; shift; t0=$(now)
  (cd "$S"; PERFORMANCE_MEASUREMENT_FILE="$OUT/$label.perf.json" flutter build "$@" "${DD[@]}" -v) > "$OUT/$label.log" 2>&1 || { grep -nE 'error|Error' "$OUT/$label.log" | sed -n 1,30p; tail -100 "$OUT/$label.log"; return 1; }
  say "$label: $(since $t0) s"; python3 "$L/perf.py" "$label" "$OUT/$label.perf.json" | tee -a "$GITHUB_STEP_SUMMARY"
}
smoke_fn() {
  python3 -m py_compile "$L"/*.py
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
open(p, "w").write(t); print(t[:600])
P
  cd "$S"; flutter precache --ios --macos 2>&1 | tail -3; flutter pub get 2>&1 | tail -5
  diff <(grep -A3 -E '^  (cupertino_icons|flutter_localized_locales):' "$E/pubspec.lock") <(grep -A3 -E '^  (cupertino_icons|flutter_localized_locales):' pubspec.lock) && echo "lock versions equal"
}
stock_ios() {
  stock stock-ios-first ios --release --no-codesign
  stock stock-ios-none ios --release --no-codesign
  local i; for i in 1 2 3; do python3 "$L/edit.py" "$S" dart; stock stock-ios-dart-$i ios --release --no-codesign; done
  echo "--- stock commands (from the verbose log of the last edit)"
  grep -E 'frontend_server|gen_snapshot|dsymutil|xcrun (cc|clang|strip)|strip -|lipo|codesign' "$OUT/stock-ios-dart-3.log" | cut -c1-2500 | head -30 || true
}
stock_ipa() { stock stock-ipa ipa --no-codesign; ls -la "$S/build/ios/archive/Runner.xcarchive/dSYMs" || true; du -sk "$S"/build/ios/archive/Runner.xcarchive/dSYMs/* || true; }
device_setup() {
  cd "$W"; openssl req -x509 -newkey rsa:2048 -nodes -keyout k.pem -out c.pem -days 30 -subj "/CN=Optlab Test" 2>/dev/null; openssl x509 -in c.pem -outform DER -out c.der
  python3 - <<'P'
import datetime, plistlib
now = datetime.datetime.now(); f = plistlib.dumps({"AppIDName": "x", "ApplicationIdentifierPrefix": ["ABCDE12345"], "TeamIdentifier": ["ABCDE12345"], "TeamName": "x", "Name": "x", "UUID": "00000000-0000-0000-0000-000000000001", "Platform": ["iOS"], "Version": 1, "TimeToLive": 365,
  "CreationDate": now - datetime.timedelta(days=1), "ExpirationDate": now + datetime.timedelta(days=300), "DeveloperCertificates": [open("c.der", "rb").read()], "ProvisionsAllDevices": True,
  "Entitlements": {"application-identifier": "ABCDE12345.com.example.helloworld", "com.apple.developer.team-identifier": "ABCDE12345", "get-task-allow": True, "keychain-access-groups": ["ABCDE12345.*"]}})
open("p.plist", "wb").write(f)
P
  openssl smime -sign -nodetach -binary -in p.plist -signer c.pem -inkey k.pem -outform DER -out "$E/optlab.mobileprovision"
  printf '\nflutter_ios_app(name = "optlab_device", app_name = "Hello World", application = ":hello_world_app", bundle_id = "com.example.helloworld", entitlements = False, provisioning_profile = "optlab.mobileprovision")\n' >> "$E/BUILD.bazel"
}
DEV=(-c opt --ios_multi_cpus=arm64 --@rules_apple//apple/build_settings:signing_certificate_name=- //:optlab_device)
MAC=(-c opt //:hello_world_macos)
fetch() { device_setup; B --nobuild "${DEV[@]}" > "$OUT/fetch.log" 2>&1 || { tail -100 "$OUT/fetch.log"; return 1; }; tail -3 "$OUT/fetch.log"; }
dev_first() { first device "${DEV[@]}"; }
dev_edits() {
  flow device-dart dart "${DEV[@]}"
  echo "--- rules command lines"
  Q -c opt --ios_multi_cpus=arm64 --@rules_apple//apple/build_settings:signing_certificate_name=- 'mnemonic("FlutterKernelCompile|FlutterAotMacho|FlutterIOSRetagDylib", deps(//:optlab_device))' --output=text 2>/dev/null | grep -E 'Mnemonic|Command Line|^\s+(exec|bazel-out|external)' | cut -c1-3000 | head -40 || true
}
sizes_ios() {
  rm -rf "$W/rules-ipa"; mkdir -p "$W/rules-ipa"; cd "$E"; ls -la bazel-bin/optlab_device.ipa; unzip -l bazel-bin/optlab_device.ipa | awk '{print $4}' | cut -d/ -f1-2 | sort | uniq -c | head
  unzip -q bazel-bin/optlab_device.ipa -d "$W/rules-ipa"
  local R; R="$(ls -d "$W"/rules-ipa/Payload/*.app)"
  python3 "$L/parts.py" "rules=$R" "stock_build_ios=$S/build/ios/iphoneos/Runner.app" "stock_archive=$S/build/ios/archive/Runner.xcarchive/Products/Applications/Runner.app" | tee "$OUT/sizes-ios.md"
  for d in "$R" "$S/build/ios/archive/Runner.xcarchive/Products/Applications/Runner.app"; do (cd "$(dirname "$d")"; rm -f "$W/z.zip"; ditto -c -k --keepParent "$(basename "$d")" "$W/z.zip"; echo "deflated zip of $d: $(stat -f %z "$W/z.zip") bytes"); done
  for d in "$R" "$S/build/ios/archive/Runner.xcarchive/Products/Applications/Runner.app"; do echo "== $d"; plutil -p "$d/Info.plist" | head -60; plutil -p "$d/Frameworks/App.framework/Info.plist"; done
  python3 "$L/parts.py" "stock_dsyms=$S/build/ios/archive/Runner.xcarchive/dSYMs" | head -30 || true
}
mac_stock() {
  stock stock-mac-first macos --release
  local i; for i in 1 2; do python3 "$L/edit.py" "$S" dart; stock stock-mac-dart-$i macos --release; done
}
mac_rules() { first mac "${MAC[@]}"; flow mac-dart dart "${MAC[@]}"; }
sizes_mac() {
  cd "$E"; ls -la bazel-bin/ | grep -i hello_world_macos || true
  rm -rf "$W/rules-mac"; mkdir -p "$W/rules-mac"; unzip -q bazel-bin/hello_world_macos.zip -d "$W/rules-mac" || true
  local R; R="$(ls -d "$W"/rules-mac/*.app | head -1)"
  python3 "$L/parts.py" "rules=$R" "stock=$(ls -d "$S"/build/macos/Build/Products/Release/*.app | head -1)" | tee "$OUT/sizes-mac.md"
}
late() { [ "$SECONDS" -lt "$1" ] || { echo "skipped: $SECONDS s gone"; return 1; }; }
smoke smoke_fn
section stock_setup stock_setup
section stock_ios stock_ios stock_setup
section fetch fetch
section dev_first dev_first fetch
section dev_edits dev_edits dev_first
section stock_ipa stock_ipa stock_ios
section sizes_ios sizes_ios dev_first stock_ipa
mac_ok() { late 1450; }
section mac_time_left mac_ok
section mac_rules mac_rules fetch mac_time_left
section mac_stock mac_stock stock_setup mac_time_left
section sizes_mac sizes_mac mac_rules mac_stock
finish
