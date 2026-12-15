#!/usr/bin/env bash
# Why the rules' iOS release AOT step takes ~15 s against ~11 s for stock's whole ios_aot target (run 49455454809), and
# the kernel 18.5 s against 16.5 s: the same commands outside Bazel, crossed (rules' flags on stock's dill and back,
# with and without --strip, the frontend server with and without kernel_filter). e2e/hello_world, one runner.
set -euo pipefail
export SMOKE_LIMIT=400 SECTION_LIMIT=1100
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" E="$HEAD/rules_flutter/e2e/hello_world" C="$RUNNER_TEMP/w/cmd"
export FV=3.47.7 FL="$RUNNER_TEMP/flutter" S="$RUNNER_TEMP/w/stock"
export PATH="$RUNNER_TEMP/flutter/bin:$PATH" CI=true FLUTTER_SUPPRESS_ANALYTICS=true GIT_CONFIG_COUNT=0
mkdir -p "$W" "$C"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
DD=(--dart-define=E2E_FLAG=from_flag --dart-define=E2E_WINNER=flag)
DEV=(-c opt --ios_multi_cpus=arm64 --@rules_apple//apple/build_settings:signing_certificate_name=-)
B() { (cd "$E"; bazel --output_base="$RUNNER_TEMP/ob" "$1" --repository_cache="$RUNNER_TEMP/rc" --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --color=no --curses=no "${@:2}"); }
smoke_fn() {
  python3 -m py_compile "$L"/*.py
  git clone --quiet --depth 1 --branch "$FV" https://github.com/flutter/flutter.git "$FL"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --version
}
stock_build() {
  rsync -a --exclude 'BUILD.bazel' --exclude 'MODULE.bazel*' --exclude '.bazel*' --exclude 'bazel-*' --exclude '*.bzl' "$E/" "$S/"
  python3 - "$S/pubspec.yaml" <<'P'
import re, sys
p = sys.argv[1]; t = open(p).read()
for n in ("path_probe", "path_probe_no_build", "unversioned_path"):
    t = re.sub(r"\n  %s:\n    path: %s\n" % (n, n), "\n", t)
open(p, "w").write(t)
P
  cd "$S"; flutter precache --ios 2>&1 | tail -1; flutter pub get 2>&1 | tail -1
  flutter build ios --release --no-codesign "${DD[@]}" -v > "$OUT/stock.log" 2>&1 || { tail -100 "$OUT/stock.log"; return 1; }
  ls -la .dart_tool/flutter_build/*/app.dill
}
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
rules_build() {
  device_setup
  B build "${DEV[@]}" //:optlab_device > "$OUT/rules.log" 2>&1 || { tail -100 "$OUT/rules.log"; return 1; }
  grep -E 'Elapsed|processes' "$OUT/rules.log" | head -10
  B aquery "${DEV[@]}" 'mnemonic("FlutterAotMacho|FlutterKernelCompile", deps(//:optlab_device))' --output=jsonproto > "$W/aq.json" 2> "$OUT/aquery.log" || { tail -50 "$OUT/aquery.log"; return 1; }
  local X; X="$(B info "${DEV[@]}" execution_root 2>/dev/null)"; echo "execroot $X"
  ls -la "$X"/bazel-out/ios_arm64-opt-*/bin/hello_world_app.dill
  python3 "$L/cmds.py" "$W/aq.json" "$X" "$OUT/stock.log" "$C"
  cmp "$X"/external/*flutter_ios_engine_release/gen_snapshot_arm64 "$FL"/bin/cache/artifacts/engine/ios-release/gen_snapshot_arm64 && echo "gen_snapshot: the same binary on both sides"
}
once() { local n; for n in rules_aot rules_aot_nostrip stock_aot stock_aot_on_rules_dill rules_aot_on_stock_dill rules_kernel rules_kernel_direct stock_kernel; do /usr/bin/time -p python3 "$L/runc.py" "$C/$n.json" 2>&1 | tr '\n' ' ' | sed "s/^/$n: /"; echo; done; ls -la "$C"; }
ab() { python3 "$L/ab.py" --name "$1" --pairs "$2" --warmup 0 --a "python3 $L/runc.py $C/$3.json" --b "python3 $L/runc.py $C/$4.json"; }
aot() {
  ab "AOT: rules (A) against stock (B), each on its own dill, outside Bazel" 5 rules_aot stock_aot
  ab "AOT: rules' flags on the rules dill (A) and on stock's dill (B)" 5 rules_aot rules_aot_on_stock_dill
  ab "AOT: rules with --strip (A) and without (B)" 5 rules_aot rules_aot_nostrip
}
kernel() {
  ab "kernel: rules through kernel_filter (A) against the frontend server alone (B)" 5 rules_kernel rules_kernel_direct
  ab "kernel: rules through kernel_filter (A) against stock's command (B)" 5 rules_kernel stock_kernel
}
smoke smoke_fn
section stock_build stock_build
section rules_build rules_build stock_build
section once once rules_build
section aot aot once
section kernel kernel once
finish
