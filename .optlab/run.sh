#!/usr/bin/env bash
# The iOS release runner is linked against App.framework (ios_app.bzl bundle_only only in dbg), so every release Dart
# edit relinks it. A = main, B = bundle_only everywhere (embedded, not linked: as `flutter build ios` does).
# e2e/hello_world, device app (-c opt, arm64, signed with a test profile): Dart edit A/B, the link's own CPU, the apps.
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" D="$RUNNER_TEMP/dc"; mkdir -p "$W"
export EA="$BASE/rules_flutter/e2e/hello_world" EB="$HEAD/rules_flutter/e2e/hello_world"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
export DEV="-c opt --ios_multi_cpus=arm64 --@rules_apple//apple/build_settings:signing_certificate_name=- --materialize_param_files //:optlab_device"
export COMMON="--repository_cache=$RUNNER_TEMP/rc --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --color=no --curses=no --verbose_failures"
B() { local s="$1"; shift; local e="$EA"; [ "$s" = b ] && e="$EB"; (cd "$e"; bazel --output_base="$RUNNER_TEMP/ob-$s" build $COMMON "$@"); }
device_setup() {
  cd "$W"; openssl req -x509 -newkey rsa:2048 -nodes -keyout k.pem -out c.pem -days 30 -subj "/CN=Optlab Test" 2>/dev/null; openssl x509 -in c.pem -outform DER -out c.der
  python3 - <<'P'
import datetime, plistlib
now = datetime.datetime(2026, 12, 1); f = plistlib.dumps({"AppIDName": "x", "ApplicationIdentifierPrefix": ["ABCDE12345"], "TeamIdentifier": ["ABCDE12345"], "TeamName": "x", "Name": "x", "UUID": "00000000-0000-0000-0000-000000000001", "Platform": ["iOS"], "Version": 1, "TimeToLive": 365,
  "CreationDate": now, "ExpirationDate": now + datetime.timedelta(days=300), "DeveloperCertificates": [open("c.der", "rb").read()], "ProvisionsAllDevices": True,
  "Entitlements": {"application-identifier": "ABCDE12345.com.example.helloworld", "com.apple.developer.team-identifier": "ABCDE12345", "get-task-allow": True, "keychain-access-groups": ["ABCDE12345.*"]}})
open("p.plist", "wb").write(f)
P
  openssl smime -sign -nodetach -binary -in p.plist -signer c.pem -inkey k.pem -outform DER -out "$W/optlab.mobileprovision"
  local e; for e in "$EA" "$EB"; do cp "$W/optlab.mobileprovision" "$e/"
    printf '\nflutter_ios_app(name = "optlab_device", app_name = "Hello World", application = ":hello_world_app", bundle_id = "com.example.helloworld", entitlements = False, provisioning_profile = "optlab.mobileprovision")\n' >> "$e/BUILD.bazel"; done
}
first() { # both sides once (shared disk cache only here, so B reuses A's Swift worker), untimed
  device_setup; local s t0
  for s in a b; do t0=$(now); B $s --disk_cache="$D" $DEV > "$OUT/first-$s.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/first-$s.log" | sed -n 1,20p; tail -100 "$OUT/first-$s.log"; return 1; }
    say "first $s: $(python3 -c "import time; print('%.1f' % (time.time() - $t0))") s; $(grep -E 'processes?:' "$OUT/first-$s.log")"; done
}
edit_ab() {
  python3 "$L/ab.py" --name "iOS device release, one Dart edit (main links App.framework vs embedded only)" --pairs 7 --warmup 1 \
    --prep-a "python3 $L/edit.py $EA dart" --a "cd $EA && bazel --output_base=$RUNNER_TEMP/ob-a build $COMMON $DEV" \
    --prep-b "python3 $L/edit.py $EB dart" --b "cd $EB && bazel --output_base=$RUNNER_TEMP/ob-b build $COMMON $DEV"
}
profiles() { local s i
  for s in a b; do for i in 1 2; do
    python3 "$L/edit.py" "$([ $s = a ] && echo "$EA" || echo "$EB")" dart
    B $s $DEV --profile="$OUT/edit-$s-$i.json.gz" --execution_log_json_file="$W/x-$s-$i.json" > "$OUT/edit-$s-$i.log" 2>&1 || { tail -100 "$OUT/edit-$s-$i.log"; return 1; }
    say "$s edit $i: $(grep -E 'processes?:|Critical Path' "$OUT/edit-$s-$i.log" | tr '\n' ' ')"
    python3 "$L/prof.py" "$OUT/edit-$s-$i.json.gz" "$s edit $i" 14
    python3 - "$W/x-$s-$i.json" <<'P'
import json, sys
dec = json.JSONDecoder(); s = open(sys.argv[1]).read(); i = 0
while i < len(s):
    while i < len(s) and s[i].isspace(): i += 1
    if i >= len(s): break
    r, i = dec.raw_decode(s, i)
    if r.get("mnemonic") in ("ObjcLink", "ImportedDynamicFrameworkProcessor", "ProcessAndSign", "BundleApp", "FlutterAotMacho", "FlutterKernelCompile"):
        print("   spawn", r.get("mnemonic"), "wall", r.get("metrics", {}).get("executionWallTime"), "hit", r.get("cacheHit"), r.get("runner"))
P
  done; done
}
linkcpu() {
  (cd "$EA"; bazel --output_base="$RUNNER_TEMP/ob-a" aquery $COMMON --output=jsonproto ${DEV% *} 'mnemonic("ObjcLink", deps(//:optlab_device))' > "$W/aq.json"; bazel --output_base="$RUNNER_TEMP/ob-a" info $COMMON execution_root > "$W/root")
  python3 "$L/linkcpu.py" "$W/aq.json" "$(cat "$W/root")" 5
}
apps() {
  local a b; a=$(ls "$RUNNER_TEMP"/ob-a/execroot/_main/bazel-out/*/bin/optlab_device.ipa | head -1); b=$(ls "$RUNNER_TEMP"/ob-b/execroot/_main/bazel-out/*/bin/optlab_device.ipa | head -1)
  # the same Dart source on both sides first
  cp "$EA/lib/common_widgets.dart" "$EB/lib/common_widgets.dart"; B b $DEV > "$OUT/same.log" 2>&1 || { tail -100 "$OUT/same.log"; return 1; }
  rm -rf "$W/ua" "$W/ub"; mkdir -p "$W/ua" "$W/ub"; unzip -q "$a" -d "$W/ua"; unzip -q "$b" -d "$W/ub"
  say "files A $(find "$W/ua" -type f | wc -l), B $(find "$W/ub" -type f | wc -l); differing: $(diff -rq "$W/ua" "$W/ub" | wc -l)"; diff -rq "$W/ua" "$W/ub" | head -20 || true
  local ra rb app; app=$(ls -d "$W"/ua/Payload/*.app | head -1); ra="$app/$(plutil -extract CFBundleExecutable raw "$app/Info.plist")"; rb="${ra/\/ua\//\/ub\/}"
  echo "runner $ra"; echo "A:"; otool -L "$ra"; echo "B:"; otool -L "$rb"
  otool -l "$ra" | grep -A3 LC_LOAD_DYLIB | grep name > "$W/la"; otool -l "$rb" | grep -A3 LC_LOAD_DYLIB | grep name > "$W/lb"; diff "$W/la" "$W/lb" || true
  ls -la "$ra" "$rb"; codesign -dvvv "$rb" 2>&1 | grep -E 'Identifier|Signature|flags' || true
  echo "App.framework/App equal? $(cmp -s "$(dirname "$ra")/Frameworks/App.framework/App" "$(dirname "$rb")/Frameworks/App.framework/App" && echo yes || echo NO)"
}

section first first
section edit_ab edit_ab first
section profiles profiles first
section linkcpu linkcpu first
section apps apps first
finish
