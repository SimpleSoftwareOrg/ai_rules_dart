#!/usr/bin/env bash
# rules_apple's swift_dylibs partial runs swift-stdlib-tool twice on every relink of a device app: `swiftlibs` (bitcode
# stripped, bundled into Frameworks/) and `swiftlibs_for_swiftsupport` (unstripped, into the .ipa's SwiftSupport/).
# e2e/hello_world (main), device release (-c opt, arm64, test profile). A = main; B = --define=apple.package_swift_support=no
# (only the second action and SwiftSupport/ go away). Measures: the two outputs' contents and who reads them, a runner
# Swift edit (relink) A/B, and profiles of that edit.
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" D="$RUNNER_TEMP/dc"; mkdir -p "$W"
export E="$HEAD/rules_flutter/e2e/hello_world"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
export DEV="-c opt --ios_multi_cpus=arm64 --@rules_apple//apple/build_settings:signing_certificate_name=- //:optlab_device"
export COMMON="--repository_cache=$RUNNER_TEMP/rc --disk_cache=$D --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --color=no --curses=no --verbose_failures"
export XB="--define=apple.package_swift_support=no"
B() { local s="$1"; shift; local x=""; [ "$s" = b ] && x="$XB"; (cd "$E"; bazel --output_base="$RUNNER_TEMP/ob-$s" build $COMMON $x "$@"); }
device_setup() {
  cd "$W"; openssl req -x509 -newkey rsa:2048 -nodes -keyout k.pem -out c.pem -days 30 -subj "/CN=Optlab Test" 2>/dev/null; openssl x509 -in c.pem -outform DER -out c.der
  python3 - <<'P'
import datetime, plistlib
now = datetime.datetime(2026, 12, 1); f = plistlib.dumps({"AppIDName": "x", "ApplicationIdentifierPrefix": ["ABCDE12345"], "TeamIdentifier": ["ABCDE12345"], "TeamName": "x", "Name": "x", "UUID": "00000000-0000-0000-0000-000000000001", "Platform": ["iOS"], "Version": 1, "TimeToLive": 365,
  "CreationDate": now, "ExpirationDate": now + datetime.timedelta(days=300), "DeveloperCertificates": [open("c.der", "rb").read()], "ProvisionsAllDevices": True,
  "Entitlements": {"application-identifier": "ABCDE12345.com.example.helloworld", "com.apple.developer.team-identifier": "ABCDE12345", "get-task-allow": True, "keychain-access-groups": ["ABCDE12345.*"]}})
open("p.plist", "wb").write(f)
P
  openssl smime -sign -nodetach -binary -in p.plist -signer c.pem -inkey k.pem -outform DER -out "$E/optlab.mobileprovision"
  printf '\nflutter_ios_app(name = "optlab_device", app_name = "Hello World", application = ":hello_world_app", bundle_id = "com.example.helloworld", entitlements = False, provisioning_profile = "optlab.mobileprovision")\n' >> "$E/BUILD.bazel"
}
first() { # both sides once, untimed (B shares the disk cache, its other configuration misses most of it)
  device_setup; local s t0
  for s in a b; do t0=$(now); B $s $DEV > "$OUT/first-$s.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/first-$s.log" | sed -n 1,20p; tail -100 "$OUT/first-$s.log"; return 1; }
    say "first $s: $(python3 -c "import time; print('%.1f' % (time.time() - $t0))") s; $(grep -E 'processes?:' "$OUT/first-$s.log")"; done
}
contents() {
  local ba bb a s f app bin
  ba=$(ls -d "$RUNNER_TEMP"/ob-a/execroot/_main/bazel-out/*/bin | while read -r d; do [ -e "$d/optlab_device.ipa" ] && echo "$d"; done | head -1)
  bb=$(ls -d "$RUNNER_TEMP"/ob-b/execroot/_main/bazel-out/*/bin | while read -r d; do [ -e "$d/optlab_device.ipa" ] && echo "$d"; done | head -1)
  echo "A bin $ba"; echo "B bin $bb"
  for s in swiftlibs swiftlibs_for_swiftsupport; do echo "== A $s"; ls -la "$ba/optlab_device-intermediates/$s" || true; (cd "$ba/optlab_device-intermediates/$s" 2>/dev/null && shasum -a 256 * 2>/dev/null) || true; done
  echo "== B (define off): intermediates"; ls "$bb/optlab_device-intermediates" | grep -i swift || true
  say "A swiftlibs: $(ls "$ba/optlab_device-intermediates/swiftlibs" | wc -l) files, swiftlibs_for_swiftsupport: $(ls "$ba/optlab_device-intermediates/swiftlibs_for_swiftsupport" 2>/dev/null | wc -l) files"
  for f in $(cd "$ba/optlab_device-intermediates/swiftlibs" && ls); do
    a="$ba/optlab_device-intermediates/swiftlibs/$f"; s="$ba/optlab_device-intermediates/swiftlibs_for_swiftsupport/$f"
    say "swiftlibs/$f vs swiftlibs_for_swiftsupport/$f: $(cmp -s "$a" "$s" && echo IDENTICAL || echo DIFFERENT) ($(stat -f %z "$a") / $(stat -f %z "$s" 2>/dev/null || echo missing) bytes)"
    cmp -l "$a" "$s" 2>/dev/null | wc -l | sed 's/^/  differing bytes: /' || true
    echo "  lipo: $(lipo -archs "$a") / $(lipo -archs "$s" 2>/dev/null)"; codesign -dv "$a" 2>&1 | grep -E 'Identifier|Authority|TeamIdentifier|Signature' | head -4 | sed 's/^/  A: /' || true
    codesign -dv "$s" 2>&1 | grep -E 'Identifier|Authority|TeamIdentifier|Signature' | head -4 | sed 's/^/  S: /' || true
    otool -l "$a" | grep -c __LLVM | sed 's/^/  __LLVM (bitcode) sections in the bundled copy: /' || true
    otool -l "$s" | grep -c __LLVM | sed 's/^/  __LLVM (bitcode) sections in the SwiftSupport copy: /' || true
  done
  for s in a b; do rm -rf "$W/u$s"; mkdir -p "$W/u$s"; unzip -q "$([ $s = a ] && echo "$ba" || echo "$bb")/optlab_device.ipa" -d "$W/u$s"
    echo "== ipa $s: top level"; ls "$W/u$s"; (cd "$W/u$s" && find . -path '*SwiftSupport*' -type f -exec ls -la {} \; ; find . -name 'libswift*' -type f -exec ls -la {} \;) || true
    say "ipa $s: $(find "$W/u$s" -type f | wc -l) files, $(du -sk "$W/u$s" | cut -f1) kB, $(stat -f %z "$([ $s = a ] && echo "$ba" || echo "$bb")/optlab_device.ipa") bytes zipped"; done
  app=$(ls -d "$W"/ua/Payload/*.app | head -1); bin="$app/$(plutil -extract CFBundleExecutable raw "$app/Info.plist")"
  echo "== main binary: minos and Swift links"; otool -l "$bin" | grep -A4 LC_BUILD_VERSION | head -6; otool -L "$bin" | grep -i swift || true
  for f in $(cd "$app/Frameworks" && ls | grep '^libswift' || true); do
    say "ipa A: Frameworks/$f vs SwiftSupport/iphoneos/$f: $(cmp -s "$app/Frameworks/$f" "$W/ua/SwiftSupport/iphoneos/$f" && echo IDENTICAL || echo DIFFERENT); vs intermediates/swiftlibs: $(cmp -s "$app/Frameworks/$f" "$ba/optlab_device-intermediates/swiftlibs/$f" && echo same || echo re-signed/different)"
    codesign -dv "$app/Frameworks/$f" 2>&1 | grep -E 'Authority|Identifier' | head -2 | sed 's/^/  bundled: /' || true; done
  echo "== files only in A / only in B"; (cd "$W/ua" && find . -type f | sort) > "$W/fa"; (cd "$W/ub" && find . -type f | sort) > "$W/fb"; comm -23 "$W/fa" "$W/fb" | sed 's/^/  A only: /'; comm -13 "$W/fa" "$W/fb" | sed 's/^/  B only: /'
  echo "== differing common files"; comm -12 "$W/fa" "$W/fb" | while read -r f; do cmp -s "$W/ua/$f" "$W/ub/$f" || echo "  differs: $f"; done
  echo "== the two SwiftStdlibCopy actions (aquery)"
  (cd "$E"; bazel --output_base="$RUNNER_TEMP/ob-a" aquery $COMMON --output=text ${DEV% *} 'mnemonic("SwiftStdlibCopy", deps(//:optlab_device))') > "$OUT/aquery.txt" 2>&1 || tail -40 "$OUT/aquery.txt"
  grep -E 'Mnemonic|Outputs|Command Line' -A2 "$OUT/aquery.txt" | head -60 || true
}
relink_ab() {
  python3 "$L/ab.py" --name "iOS device release, runner Swift edit (relink): two SwiftStdlibCopy vs one" --pairs 12 --warmup 1 \
    --prep-a "python3 $L/edit.py $E swift_ios_class" --a "cd $E && bazel --output_base=$RUNNER_TEMP/ob-a build $COMMON $DEV" \
    --prep-b "python3 $L/edit.py $E swift_ios_class" --b "cd $E && bazel --output_base=$RUNNER_TEMP/ob-b build $COMMON $XB $DEV"
}
profiles() { local s i
  for s in a b; do for i in 1 2; do
    python3 "$L/edit.py" "$E" swift_ios_class
    B $s $DEV --profile="$OUT/edit-$s-$i.json.gz" > "$OUT/edit-$s-$i.log" 2>&1 || { tail -100 "$OUT/edit-$s-$i.log"; return 1; }
    say "$s swift edit $i: $(grep -E 'processes?:|Critical Path' "$OUT/edit-$s-$i.log" | tr '\n' ' ')"
    python3 "$L/prof.py" "$OUT/edit-$s-$i.json.gz" "$s swift edit $i" 14
    ls -la "$RUNNER_TEMP"/ob-$s/execroot/_main/bazel-out/ios_arm64-opt-*/bin/optlab_device-intermediates/swiftlibs* 2> /dev/null | head -12 || true
  done; done
}

section first first
section relink_ab relink_ab first
section profiles profiles first
section contents contents first
finish
