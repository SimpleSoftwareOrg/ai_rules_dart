#!/usr/bin/env bash
# iOS app of e2e/hello_world. Sides: base (main); link (this branch: flutter_assets linked instead of copied); tree (main with rules_apple's directory outputs); watch (main with --watchfs). Debug on the simulator, then release for a device.
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" L="$HEAD/.optlab"; HB="$BASE/rules_flutter/e2e/hello_world"; HH="$HEAD/rules_flutter/e2e/hello_world"
echo "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')" | tee -a "$GITHUB_STEP_SUMMARY"
TREE=--@rules_apple//apple/build_settings:use_tree_artifacts_outputs
SB="base $HB"; SL="link $HH"; ST="tree $HB $TREE"; SW="watch $HB --watchfs"
# Every side: no header list in the C++ compiles and the Swift worker at -O0, for a short first build; no shared cache, so each side runs its own actions.
export FAST='--repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --host_per_file_copt=.*/(abseil-cpp|rules_swift|protobuf|nlohmann_json|upb|zlib)[^/]*/.*[.](cc|cpp|c)$@-O0,-g0'
SIM=(-c dbg --ios_multi_cpus=sim_arm64 //:hello_world_ios)
seed() { # SIDE WORKSPACE FLAGS...: first build of a side; actions shared through the disk cache
  local s="$1" w="$2"; shift 2; (cd "$w"; last 4 bazel --output_base="$RUNNER_TEMP/ob-$s" build --repository_cache="$RUNNER_TEMP/rc" $FAST --symlink_prefix="$RUNNER_TEMP/bz-$s-" --color=no --curses=no "$@"); df -h "$RUNNER_TEMP" | tail -1
}
first() { seed base "$HB" "${SIM[@]}"; seed link "$HH" "${SIM[@]}"; seed tree "$HB" $TREE "${SIM[@]}"; }
sim_asset() { python3 "$L/rounds.py" sim-asset asset 10 "$SB" "$SL" "$ST" -- "${SIM[@]}"; python3 "$L/same.py" "$RUNNER_TEMP"/bz-{base,link}-bin/hello_world_ios.ipa; for s in base link tree; do python3 "$L/prof.py" "$OUT/sim-asset-$s.json.gz" "$s" 8; done; }
sim_dart() { python3 "$L/rounds.py" sim-dart dart 10 "$SB" "$ST" -- "${SIM[@]}"; for s in base tree; do python3 "$L/prof.py" "$OUT/sim-dart-$s.json.gz" "$s" 8; done; }
sim_none() { python3 "$L/rounds.py" sim-none none 10 "$SB" "$SW" -- "${SIM[@]}"; for s in base watch; do python3 "$L/prof.py" "$OUT/sim-none-$s.json.gz" "$s" 3; done; }
sim_swift() { python3 "$L/rounds.py" sim-swift swift 10 "$SB" "$ST" -- "${SIM[@]}"; }
tree_same() { # the directory of `tree` against the .ipa of `base`
  cd "$RUNNER_TEMP"; rm -rf x; mkdir x; unzip -q bz-base-bin/hello_world_ios.ipa -d x; diff -r x/Payload/*.app bz-tree-bin/hello_world_ios_archive-root/Payload/*.app && echo "directory and .ipa hold the same files"
}
device_setup() {
  cd "$RUNNER_TEMP"; openssl req -x509 -newkey rsa:2048 -nodes -keyout k.pem -out c.pem -days 30 -subj "/CN=Optlab Test" 2>/dev/null; openssl x509 -in c.pem -outform DER -out c.der
  python3 - <<'P'
import datetime, plistlib
now = datetime.datetime.now(); f = plistlib.dumps({"AppIDName": "x", "ApplicationIdentifierPrefix": ["ABCDE12345"], "TeamIdentifier": ["ABCDE12345"], "TeamName": "x", "Name": "x", "UUID": "00000000-0000-0000-0000-000000000001", "Platform": ["iOS"], "Version": 1, "TimeToLive": 365,
  "CreationDate": now - datetime.timedelta(days=1), "ExpirationDate": now + datetime.timedelta(days=300), "DeveloperCertificates": [open("c.der", "rb").read()], "ProvisionsAllDevices": True,
  "Entitlements": {"application-identifier": "ABCDE12345.com.example.helloworld", "com.apple.developer.team-identifier": "ABCDE12345", "get-task-allow": True, "keychain-access-groups": ["ABCDE12345.*"]}})
open("p.plist", "wb").write(f)
P
  for d in "$HB" "$HH"; do openssl smime -sign -nodetach -binary -in p.plist -signer c.pem -inkey k.pem -outform DER -out "$HB/optlab.mobileprovision"; [ "$d" = "$HB" ] || cp "$HB/optlab.mobileprovision" "$d/"
    printf '\nflutter_ios_app(name = "optlab_device", app_name = "Hello World", application = ":hello_world_app", bundle_id = "com.example.helloworld", entitlements = False, provisioning_profile = "optlab.mobileprovision")\n' >> "$d/BUILD.bazel"; done
}
DEV=(-c opt --ios_multi_cpus=arm64 --@rules_apple//apple/build_settings:signing_certificate_name=- //:optlab_device)
device() { device_setup; seed base "$HB" "${DEV[@]}"; seed link "$HH" "${DEV[@]}"; python3 "$L/rounds.py" device-asset asset 10 "$SB" "$SL" -- "${DEV[@]}"; seed base2 "$HB" "${DEV[@]}" > /dev/null; echo "base against base in another output base:"; python3 "$L/same.py" "$RUNNER_TEMP"/bz-{base,base2}-bin/optlab_device.ipa; echo "base against link:"; python3 "$L/same.py" "$RUNNER_TEMP"/bz-{base,link}-bin/optlab_device.ipa; for s in base link; do python3 "$L/prof.py" "$OUT/device-asset-$s.json.gz" "$s" 8; done; }
unit() { cd "$HEAD/rules_flutter"; last 8 bazel --output_base="$RUNNER_TEMP/ob-unit" test --repository_cache="$RUNNER_TEMP/rc" --color=no --curses=no //flutter/tests:ios_split_debug_assets_test; }
section first first
section sim_asset sim_asset first
section sim_dart sim_dart first
section sim_swift sim_swift first
section tree_same tree_same sim_swift
section device device first
section unit unit
finish
