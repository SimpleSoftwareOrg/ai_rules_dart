#!/usr/bin/env bash
# Where the time goes in the daily flows of an Apple app on the default backend: e2e/hello_world on the iOS simulator, on macOS, and for a device (-c opt).
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" E="$HEAD/rules_flutter/e2e/hello_world"; mkdir -p "$W"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
export GIT_CONFIG_COUNT=0
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
printf 'E: %s\n' "$E"
B() { (cd "$E"; bazel --output_base="$RUNNER_TEMP/ob" build --repository_cache="$RUNNER_TEMP/rc" --verbose_failures --color=no --curses=no "$@"); }
flow() { # LABEL EDIT FLAGS-AND-TARGET: the edit twice with a profile, once with an execution log
  local label="$1" edit="$2" i t0; shift 2
  for i in 1 2; do
    python3 "$L/edit.py" "$E" "$edit"; t0=$(now); B "$@" --profile="$OUT/$label-$i.json.gz" > "$OUT/$label-$i.log" 2>&1 || { tail -100 "$OUT/$label-$i.log"; return 1; }
    say "$label run $i: $(python3 -c "import time; print('%.2f' % (time.time() - $t0))") s; $(grep -E 'processes?:|process:|Critical Path' "$OUT/$label-$i.log" | tr '\n' ' ')"
  done
  python3 "$L/prof.py" "$OUT/$label-2.json.gz" "$label" 45
  [ "$edit" = none ] || { python3 "$L/edit.py" "$E" "$edit"; B "$@" --execution_log_json_file="$W/x.json" > "$OUT/$label-x.log" 2>&1 || { tail -100 "$OUT/$label-x.log"; return 1; }; python3 "$L/waste.py" "$W/state.json" "$W/x.json" "$label"; rm -f "$W/x.json"; }
}
first() { # LABEL FLAGS-AND-TARGET
  local label="$1" t0; shift; t0=$(now)
  B "$@" --execution_log_json_file="$W/x.json" --profile="$OUT/$label-first.json.gz" > "$OUT/$label-first.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/$label-first.log" | sed -n 1,20p; tail -100 "$OUT/$label-first.log"; return 1; }
  say "$label first build: $(python3 -c "import time; print('%.1f' % (time.time() - $t0))") s; $(grep -E 'processes?:|Critical Path' "$OUT/$label-first.log" | tr '\n' ' ')"
  python3 "$L/prof.py" "$OUT/$label-first.json.gz" "$label first" 30; python3 "$L/waste.py" "$W/state.json" "$W/x.json" ""; rm -f "$W/x.json"
}
ios_flags() { echo -c dbg --ios_multi_cpus=sim_arm64 //:hello_world_ios; }
fetch() { (cd "$E"; bazel --output_base="$RUNNER_TEMP/ob" build --repository_cache="$RUNNER_TEMP/rc" --nobuild $(ios_flags)) > "$OUT/fetch.log" 2>&1 || { tail -100 "$OUT/fetch.log"; return 1; }; tail -5 "$OUT/fetch.log"; }
ios_first() { first ios $(ios_flags); }
ios_edits() { for e in none dart asset swift_ios swift_ios_comment plist_ios; do flow ios-$e $e $(ios_flags); done; }
mac_first() { first mac -c dbg //:hello_world_macos; }
mac_edits() { for e in none dart asset swift_macos plist_macos; do flow mac-$e $e -c dbg //:hello_world_macos; done; }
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
dev_first() { device_setup; first device "${DEV[@]}"; }
dev_edits() { for e in none dart asset swift_ios; do flow device-$e $e "${DEV[@]}"; done; }
sizes() { cd "$E"; ls -la bazel-bin/*.ipa bazel-bin/*.zip 2>/dev/null; for f in bazel-bin/hello_world_ios.ipa; do unzip -l "$f" | sort -rn | sed -n 1,15p; done; }
section fetch fetch
section ios_first ios_first fetch
section ios_edits ios_edits ios_first
section mac_first mac_first fetch
section mac_edits mac_edits mac_first
section dev_first dev_first fetch
section dev_edits dev_edits dev_first
section sizes sizes ios_first
finish
