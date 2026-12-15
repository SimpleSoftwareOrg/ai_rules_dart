#!/usr/bin/env bash
# Shared-cache key stability of the Apple flows (e2e/hello_world: iOS simulator dbg, iOS device opt, macOS dbg).
# run1: checkout 1, output base 1, disk cache D. run2: checkout 2 at another path, output base 2, the same D: every
# spawn that is not a hit is explained against run1. run3: checkout 1, output base 3, no cache: spawns with equal keys
# whose outputs differ from run1 (non-determinism).
set -euo pipefail
export SECTION_LIMIT=1300
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" L="$HEAD/.optlab" W="$RUNNER_TEMP/w" C2="$RUNNER_TEMP/elsewhere/deeper/checkout" D="$RUNNER_TEMP/disk-cache"
mkdir -p "$W" "$OUT/logs"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
since() { python3 -c "import time; print('%.1f' % (time.time() - $1))"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' '), xcode-select $(xcode-select -p)"
CFG_sim="-c dbg --ios_multi_cpus=sim_arm64 //:hello_world_ios"
CFG_dev="-c opt --ios_multi_cpus=arm64 --@rules_apple//apple/build_settings:signing_certificate_name=- //:optlab_device"
CFG_mac="-c dbg //:hello_world_macos"
run() { # RUN CHECKOUT OUTPUT-BASE CACHE-FLAG: the three builds, an execution log each
  local r="$1" co="$2" ob="$3" cache="$4" c t0
  for c in sim dev mac; do
    t0=$(now)
    (cd "$co/rules_flutter/e2e/hello_world"; eval bazel --output_base="$ob" build --repository_cache="$RUNNER_TEMP/rc" --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --color=no --curses=no --verbose_failures $cache --execution_log_json_file="$W/$r-$c.json" '$CFG_'"$c") > "$OUT/$r-$c.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/$r-$c.log" | sed -n 1,20p; tail -100 "$OUT/$r-$c.log"; return 1; }
    say "$r $c: $(since $t0) s; $(grep -E 'processes?:' "$OUT/$r-$c.log" | tr '\n' ' ')"
  done
  (cd "$co/rules_flutter/e2e/hello_world"; bazel --output_base="$ob" shutdown)
}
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
  local co; for co in "$HEAD" "$C2"; do
    cp "$W/optlab.mobileprovision" "$co/rules_flutter/e2e/hello_world/"
    printf '\nflutter_ios_app(name = "optlab_device", app_name = "Hello World", application = ":hello_world_app", bundle_id = "com.example.helloworld", entitlements = False, provisioning_profile = "optlab.mobileprovision")\n' >> "$co/rules_flutter/e2e/hello_world/BUILD.bazel"
  done
}
setup() { mkdir -p "$(dirname "$C2")"; git -C "$HEAD" worktree add --detach "$C2" HEAD; device_setup; ls -la "$C2/rules_flutter/e2e/hello_world" | head -3; }
run1() { run run1 "$HEAD" "$RUNNER_TEMP/ob1" "--disk_cache=$D"; du -sh "$D"; }
run2() { run run2 "$C2" "$RUNNER_TEMP/ob2" "--disk_cache=$D"; }
cmp_cache() { local c; for c in sim dev mac; do python3 "$L/cmp.py" cache "$W/run1-$c.json" "$W/run2-$c.json" "$c: run2 (other checkout path, other output base) against run1's disk cache"; done; }
run3() { run run3 "$HEAD" "$RUNNER_TEMP/ob3" ""; }
cmp_det() { local c; for c in sim dev mac; do python3 "$L/cmp.py" determinism "$W/run1-$c.json" "$W/run3-$c.json" "$c: run3 (same checkout, new output base, no cache) against run1"; done; }
outputs() { # the apps themselves: equal between run1 and run3?
  local a b; for a in "$RUNNER_TEMP"/ob1/execroot/_main/bazel-out/*/bin/{hello_world_ios.ipa,optlab_device.ipa,hello_world_macos.zip}; do
    b="${a/ob1/ob3}"; [ -f "$a" ] && [ -f "$b" ] || continue
    if cmp -s "$a" "$b"; then echo "equal: ${a##*/bazel-out/}"; else echo "DIFFERENT: ${a##*/bazel-out/}"; mkdir -p "$W/u1" "$W/u3"; rm -rf "$W/u1/"* "$W/u3/"*; unzip -q "$a" -d "$W/u1"; unzip -q "$b" -d "$W/u3"; diff -rq "$W/u1" "$W/u3" | head -20 || true; fi
  done
}
run4() { # (skipped past 19 min, to keep the job under 30) the same Xcode reached through another path (DEVELOPER_DIR), checkout 2, a new output base, the same cache
  if (( SECONDS > 1140 )); then echo "skipped: $SECONDS s gone"; return 0; fi
  local X; X="$(xcode-select -p)"; X="${X%/Contents/Developer}"; mkdir -p "$RUNNER_TEMP/xc"; ln -s "$(cd "$X" && pwd -P)" "$RUNNER_TEMP/xc/Xcode-elsewhere.app"
  echo "Xcode $X -> $RUNNER_TEMP/xc/Xcode-elsewhere.app"
  DEVELOPER_DIR="$RUNNER_TEMP/xc/Xcode-elsewhere.app/Contents/Developer" run run4 "$C2" "$RUNNER_TEMP/ob4" "--disk_cache=$D"
}
cmp_xcode() { local c; [[ -f "$W/run4-sim.json" ]] || return 0; for c in sim dev mac; do python3 "$L/cmp.py" cache "$W/run1-$c.json" "$W/run4-$c.json" "$c: run4 (Xcode through another path) against run1's disk cache"; done; }
keep() { cd "$W"; for f in run*.json; do gzip -c "$f" > "$OUT/logs/$f.gz"; done; ls -la "$OUT/logs"; }
section setup setup
section run1 run1 setup
section run2 run2 run1
section cmp_cache cmp_cache run2
section run3 run3 run1
section cmp_det cmp_det run3
section outputs outputs run3
section run4 run4 run2
section cmp_xcode cmp_xcode run4
section keep keep run1
finish
