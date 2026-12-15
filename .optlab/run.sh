#!/usr/bin/env bash
# Non-deterministic `exe` tools (kernel_filter, macho_edit, merge_plists) on macOS and what they cost a shared cache.
# Per side (A = main, B = main + #831's app_jit_snapshot.dart: gen_snapshot writes the Mach-O dylib beside the output):
#   m1: checkout 1, output base 1, disk cache D: iOS device release app of e2e/hello_world (fills D).
#   m2: checkout 2 at another path, output base 2, the same D, every DartCompile (the tool compiles) not cached
#       (--modify_execution_info=DartCompile=+no-cache): a second machine that compiled the tools itself.
#   Then: which spawns of m2 missed D and why (cmp.py), and the tools of m1 and m2 byte by byte (bindiff.py).
set -euo pipefail
export SECTION_LIMIT=1300
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" L="$HEAD/.optlab" W="$RUNNER_TEMP/w" D="$RUNNER_TEMP/disk-cache"
export A2="$RUNNER_TEMP/elsewhere/a/deeper/checkout" B2="$RUNNER_TEMP/other/b/checkout"
mkdir -p "$W" "$OUT/logs"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
since() { python3 -c "import time; print('%.1f' % (time.time() - $1))"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
CFG="-c opt --ios_multi_cpus=arm64 --@rules_apple//apple/build_settings:signing_certificate_name=- //:optlab_device"
build() { # NAME CHECKOUT OUTPUT-BASE EXTRA-FLAGS
  local r="$1" co="$2" ob="$3" extra="$4" t0; t0=$(now)
  (cd "$co/rules_flutter/e2e/hello_world"; eval bazel --output_base="$ob" build --repository_cache="$RUNNER_TEMP/rc" --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --color=no --curses=no --verbose_failures --disk_cache="$D" $extra --execution_log_json_file="$W/$r.json" $CFG) > "$OUT/$r.log" 2>&1 || { grep -nE 'ERROR|error:' "$OUT/$r.log" | sed -n 1,20p; tail -100 "$OUT/$r.log"; return 1; }
  say "$r: $(since $t0) s; $(grep -E 'processes?:' "$OUT/$r.log" | tr '\n' ' ')"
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
  local co; for co in "$BASE" "$A2" "$HEAD" "$B2"; do
    cp "$W/optlab.mobileprovision" "$co/rules_flutter/e2e/hello_world/"
    printf '\nflutter_ios_app(name = "optlab_device", app_name = "Hello World", application = ":hello_world_app", bundle_id = "com.example.helloworld", entitlements = False, provisioning_profile = "optlab.mobileprovision")\n' >> "$co/rules_flutter/e2e/hello_world/BUILD.bazel"
  done
}
setup() {
  mkdir -p "$(dirname "$A2")" "$(dirname "$B2")"
  git -C "$HEAD" worktree add --detach "$A2" "$(git -C "$BASE" rev-parse HEAD)"; git -C "$HEAD" worktree add --detach "$B2" HEAD
  git -C "$A2" diff --stat "$(git -C "$HEAD" rev-parse HEAD)" -- rules_dart | tail -1
  device_setup
}
tools() { # OUTPUT-BASE: the exec-configuration tool binaries of both modules
  find "$1/execroot/_main/bazel-out" -maxdepth 9 -path '*-exec/bin/external/ai_rules_*/private/tools/*' -type f \( -perm -u+x -o -name '*.aot' -o -name '*.snapshot' \) 2>/dev/null | grep -v '\.runfiles' | sort
}
tooldiff() { # OB1 OB2 LABEL
  say "### tools $3"
  local t rel other
  for t in $(tools "$1"); do
    rel="${t#$1/}"; other="$2/$rel"
    [ -f "$other" ] || { echo "only in first: $rel"; continue; }
    if cmp -s "$t" "$other"; then say "equal: ${rel##*/bin/external/}"; else say "DIFFERENT: ${rel##*/bin/external/}"; python3 "$L/bindiff.py" "$t" "$other" | tee -a "$OUT/bindiff.txt"; fi
  done
}
m1a() { build m1a "$BASE" "$RUNNER_TEMP/ob-a1" ""; du -sh "$D"; }
m2a() { build m2a "$A2" "$RUNNER_TEMP/ob-a2" "--modify_execution_info=DartCompile=+no-cache"; }
cmpa() { python3 "$L/cmp.py" cache "$W/m1a.json" "$W/m2a.json" "A main: m2 (other checkout, tools compiled again) against m1's disk cache"; tooldiff "$RUNNER_TEMP/ob-a1" "$RUNNER_TEMP/ob-a2" "A main, checkout 1 vs checkout 2"; }
m1b() { build m1b "$HEAD" "$RUNNER_TEMP/ob-b1" ""; }
m2b() { build m2b "$B2" "$RUNNER_TEMP/ob-b2" "--modify_execution_info=DartCompile=+no-cache"; }
cmpb() { python3 "$L/cmp.py" cache "$W/m1b.json" "$W/m2b.json" "B #831: m2 (other checkout, tools compiled again) against m1's disk cache"; tooldiff "$RUNNER_TEMP/ob-b1" "$RUNNER_TEMP/ob-b2" "B #831, checkout 1 vs checkout 2"; }
apps() {
  local x a b; for x in a b; do
    a=$(ls "$RUNNER_TEMP"/ob-${x}1/execroot/_main/bazel-out/*/bin/optlab_device.ipa | head -1); b="${a/ob-${x}1/ob-${x}2}"
    if cmp -s "$a" "$b"; then say "$x: optlab_device.ipa equal between checkout 1 and 2"; else say "$x: optlab_device.ipa DIFFERENT between checkout 1 and 2"; fi
  done
  a=$(ls "$RUNNER_TEMP"/ob-a1/execroot/_main/bazel-out/*/bin/optlab_device.ipa | head -1); b="${a/ob-a1/ob-b1}"
  mkdir -p "$W/ua" "$W/ub"; unzip -q "$a" -d "$W/ua"; unzip -q "$b" -d "$W/ub"; diff -rq "$W/ua" "$W/ub" | head -20 || true
  echo "(A against B differs where the signature covers paths of the build or not at all: informative)"
}
oso() { # the N_OSO / temp paths inside the tools of A, as nm sees them in the embedded snapshot
  local t; for t in $(tools "$RUNNER_TEMP/ob-a1" | grep -E 'kernel_filter$|macho_edit$|merge_plists$'); do echo "== ${t##*/}"; strings -a "$t" | grep -E '^/|snapshot\.(aot|dylib)' | grep -vE '^/(usr|System|Library)/' | head -5; done
  for t in $(tools "$RUNNER_TEMP/ob-b1" | grep -E 'kernel_filter$|macho_edit$|merge_plists$'); do echo "== B ${t##*/}"; strings -a "$t" | grep -E 'snapshot\.(aot|dylib)' | head -3; done
}
keep() { cd "$W"; for f in m*.json; do gzip -c "$f" > "$OUT/logs/$f.gz"; done; ls -la "$OUT/logs"; }
section setup setup
section m1a m1a setup
section m2a m2a m1a
section cmpa cmpa m2a
section m1b m1b setup
section m2b m2b m1b
section cmpb cmpb m2b
section apps apps m2b
section oso oso m1b
section keep keep m1a
finish
