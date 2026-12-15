#!/usr/bin/env bash
# #792 (flutter_assets linked into App.framework) under rules_apple's tree-artifact bundler, the configuration #748
# (global flag), #820 and #841 (transition) create. A = main, B = #792 as filed, C = #792 that copies under that bundler.
# e2e/hello_world: device release and simulator debug with --@rules_apple//apple/build_settings:use_tree_artifacts_outputs.
set -euo pipefail
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w" L="$HEAD/.optlab" D="$RUNNER_TEMP/dc" CB="$RUNNER_TEMP/co-b"; mkdir -p "$W"
export EA="$BASE/rules_flutter/e2e/hello_world" EB="$CB/rules_flutter/e2e/hello_world" EC="$HEAD/rules_flutter/e2e/hello_world"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
now() { python3 -c 'import time; print(time.time())'; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
export TREE="--@rules_apple//apple/build_settings:use_tree_artifacts_outputs"
export DEV="-c opt --ios_multi_cpus=arm64 --@rules_apple//apple/build_settings:signing_certificate_name=- //:optlab_device"
export SIM="-c dbg --ios_multi_cpus=sim_arm64 //:hello_world_ios"
export NOC="--modify_execution_info=^(BundleTreeApp|BundleApp|ProcessAndSign|ImportedDynamicFrameworkProcessor|FlutterIOSCopyAssets|FlutterIOSDebugAssets)$=+no-cache"
export COMMON="--repository_cache=$RUNNER_TEMP/rc --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 --color=no --curses=no --verbose_failures"
ws() { case "$1" in a) echo "$EA";; b) echo "$EB";; c) echo "$EC";; esac; }
B() { local s="$1"; shift; (cd "$(ws $s)"; bazel --output_base="$RUNNER_TEMP/ob-$s" build $COMMON "$@"); }
try() { # SIDE LABEL FLAGS...: one build, reported; 0/1 in $W/ok-LABEL-SIDE
  local s="$1" l="$2" t0 rc=0; shift 2; t0=$(now)
  B $s "$@" > "$OUT/$l-$s.log" 2>&1 || rc=$?
  if [ $rc = 0 ]; then echo 1 > "$W/ok-$l-$s"; say "$l $s: built in $(python3 -c "import time; print('%.1f' % (time.time() - $t0))") s; $(grep -E 'processes?:' "$OUT/$l-$s.log")"
  else echo 0 > "$W/ok-$l-$s"; say "$l $s: FAILED"; grep -nE 'ERROR|Error|error:' "$OUT/$l-$s.log" | sed -n 1,12p | cut -c1-400; fi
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
  local e; for e in "$EA" "$EB" "$EC"; do cp "$W/optlab.mobileprovision" "$e/"
    printf '\nflutter_ios_app(name = "optlab_device", app_name = "Hello World", application = ":hello_world_app", bundle_id = "com.example.helloworld", entitlements = False, provisioning_profile = "optlab.mobileprovision")\n' >> "$e/BUILD.bazel"; done
}
setup() {
  git -C "$HEAD" worktree add --detach "$CB" "$(git -C "$HEAD" log --format=%H --grep='#792 as filed' -1)"
  git -C "$CB" log --oneline -1; git -C "$HEAD" diff --stat "$(git -C "$CB" rev-parse HEAD)" HEAD -- rules_flutter | tail -2
  device_setup
}
app_of() { # SIDE TARGET CONFIG-WORD: the .app directory a tree build left
  ls -d "$RUNNER_TEMP/ob-$1/execroot/_main/bazel-out/"*"$3"*/bin/"$2"_archive-root/Payload/*.app 2>/dev/null | head -1
}
describe() { # SIDE TARGET CONFIG-GLOB
  local a; a="$(app_of "$1" "$2" "$3")"; [ -n "$a" ] || { echo "$1: no $2.app"; return 0; }
  local fa="$a/Frameworks/App.framework/flutter_assets"
  echo "$1: $a"; echo "   App.framework/flutter_assets: $( [ -L "$fa" ] && echo "SYMLINK -> $(readlink "$fa")" || ([ -d "$fa" ] && echo "directory, $(find "$fa" -type f | wc -l) files" || echo absent))"
  echo "   root flutter_assets: $( [ -L "$a/flutter_assets" ] && echo SYMLINK || ([ -d "$a/flutter_assets" ] && echo "directory, $(find "$a/flutter_assets" | wc -l) entries" || echo absent))"
  (cd "$a" && find . -type f -o -type l | sort | while read -r f; do echo "$f $(shasum -a 256 < "$f" | cut -c1-16)"; done) > "$W/list-$1-$2-${3//[^a-z]/}"
  echo "   $(wc -l < "$W/list-$1-$2-${3//[^a-z]/}") files and links"
}
dev_tree() { local s; for s in a b c; do try $s devtree $TREE --disk_cache="$D" "$NOC" $DEV; done
  for s in a b c; do describe $s optlab_device "-opt"; done
  for s in b c; do if [ -f "$W/list-$s-optlab_device-opt" ]; then echo "== A vs $s (device, tree):"; diff "$W/list-a-optlab_device-opt" "$W/list-$s-optlab_device-opt" | head -12 || true; fi; done; }
dev_tree_ab() { # asset edit, device release, tree bundler: main against #792 as filed if that built, else against C
  local o=b; [ "$(cat "$W/ok-devtree-b")" = 1 ] || o=c
  python3 "$L/ab.py" --name "device release asset edit, tree bundler, main vs $o" --pairs 8 --warmup 1 \
    --prep-a "python3 $L/edit.py $EA asset" --a "cd $EA && bazel --output_base=$RUNNER_TEMP/ob-a build $COMMON $TREE $DEV" \
    --prep-b "python3 $L/edit.py $(ws $o) asset" --b "cd $(ws $o) && bazel --output_base=$RUNNER_TEMP/ob-$o build $COMMON $TREE $DEV"
  local s; for s in a $o; do python3 "$L/edit.py" "$(ws $s)" asset; B $s $TREE $DEV --profile="$OUT/devtree-$s.json.gz" > "$OUT/devtree-p-$s.log" 2>&1; python3 "$L/prof.py" "$OUT/devtree-$s.json.gz" "device tree asset edit $s" 10; done
}
sim_tree() { local s; for s in a b c; do try $s simtree $TREE --disk_cache="$D" "$NOC" $SIM; done
  for s in a b c; do describe $s hello_world_ios "-dbg"; done
  for s in b c; do [ -f "$W/list-$s-hello_world_ios-dbg" ] && { echo "== A vs $s (sim dbg, tree):"; diff "$W/list-a-hello_world_ios-dbg" "$W/list-$s-hello_world_ios-dbg" | head -12 || true; }; done
  [ "$(cat "$W/ok-simtree-c")" = 1 ]; }
sim_zip() { try c simzip --disk_cache="$D" "$NOC" $SIM; [ "$(cat "$W/ok-simzip-c")" = 1 ]; }
dev_zip_ab() { # the default zip bundler: main vs C (the symlink path), as #792 measured; skipped late in the job
  if (( SECONDS > 1260 )); then echo "skipped: $SECONDS s gone"; return 0; fi
  python3 "$L/ab.py" --name "device release asset edit, zip bundler, main vs C" --pairs 6 --warmup 1 \
    --prep-a "python3 $L/edit.py $EA asset" --a "cd $EA && bazel --output_base=$RUNNER_TEMP/ob-a build $COMMON $DEV" \
    --prep-b "python3 $L/edit.py $EC asset" --b "cd $EC && bazel --output_base=$RUNNER_TEMP/ob-c build $COMMON $DEV"
}
linkcpu() { # main's release runner link (ObjcLink) alone, CPU: it reruns on every release Dart edit beside the framework import
  B a --materialize_param_files $DEV > "$OUT/lk.log" 2>&1 || { tail -100 "$OUT/lk.log"; return 1; }
  (cd "$EA"; bazel --output_base="$RUNNER_TEMP/ob-a" aquery $COMMON --output=jsonproto ${DEV% *} 'mnemonic("ObjcLink", deps(//:optlab_device))' > "$W/aq.json"; bazel --output_base="$RUNNER_TEMP/ob-a" info $COMMON execution_root > "$W/root")
  DEVELOPER_DIR="$(xcode-select -p)" SDKROOT="$(xcrun --sdk iphoneos --show-sdk-path)" python3 "$L/linkcpu.py" "$W/aq.json" "$(cat "$W/root")" 5
}
section setup setup
section dev_tree dev_tree setup
section dev_tree_ab dev_tree_ab dev_tree
section sim_tree sim_tree setup
section sim_zip sim_zip setup
section dev_zip_ab dev_zip_ab dev_tree
section linkcpu linkcpu dev_tree
finish
