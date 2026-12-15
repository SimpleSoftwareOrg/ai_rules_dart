#!/usr/bin/env bash
# Audit of #820 / #792: #792 (flutter_assets linked, not copied) was checked only through rules_apple's zip bundler; #820
# (and #748's global flag) switch iOS simulator apps to the tree-artifact bundler. Here both changes together (HEAD =
# base + #820 + #792): (1) hello_world_ios with tree outputs against base's .ipa, file by file, and any symlink left in
# the directory; (2) that directory installed the way the #820 runner does it (writable cp -c clone) on a simulator,
# the installed flutter_assets compared again; (3) e2e/integration_ios //:app_test with both changes.
set -euo pipefail
export SECTION_LIMIT=1100
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" W="$RUNNER_TEMP/w"; mkdir -p "$W" "$OUT"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
FAST=(--repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0 '--host_per_file_copt=.*/(abseil-cpp|rules_swift|protobuf|nlohmann_json|upb|zlib)[^/]*/.*[.](cc|cpp|c)$@-O0,-g0')
TREE=--@rules_apple//apple/build_settings:use_tree_artifacts_outputs
SIM=(-c dbg --ios_multi_cpus=sim_arm64 //:hello_world_ios)
Bz() { local s="$1" d="$2"; shift 2; (cd "$d"; bazel --output_base="$RUNNER_TEMP/ob-$s" build --repository_cache="$RUNNER_TEMP/rc" --disk_cache="$RUNNER_TEMP/dc" "${FAST[@]}" --color=no --curses=no "$@") > "$OUT/$s.log" 2>&1 || { tail -60 "$OUT/$s.log"; return 1; }; }
hello() {
  Bz base "$BASE/rules_flutter/e2e/hello_world" "${SIM[@]}"
  Bz both "$HEAD/rules_flutter/e2e/hello_world" "$TREE" "${SIM[@]}"
  rm -rf "$W/base"; mkdir -p "$W/base"; unzip -q "$BASE/rules_flutter/e2e/hello_world/bazel-bin/hello_world_ios.ipa" -d "$W/base"
  A="$(ls -d "$W"/base/Payload/*.app)"; T="$(ls -d "$HEAD"/rules_flutter/e2e/hello_world/bazel-bin/hello_world_ios.app 2>/dev/null || ls -d "$HEAD"/rules_flutter/e2e/hello_world/bazel-bin/hello_world_ios_archive-root/Payload/*.app)"
  echo "base .ipa app: $A"; echo "both (#820 + #792, tree outputs): $T"; echo "$T" > "$W/tree_path"
  echo "symlinks in the directory output: $(find "$T" -type l | wc -l)"; find "$T" -type l | head -5 | while read -r l; do echo "  $l -> $(readlink "$l")"; done
  diff -r "$A" "$T" > "$W/d.txt" && say "hello_world_ios: base .ipa and #820+#792 directory hold the same files, byte for byte" || { say "hello_world_ios: DIFFERENT"; head -30 "$W/d.txt"; }
}
install() {
  local T C U; T="$(cat "$W/tree_path")"; C="$W/clone/$(basename "$T")"; mkdir -p "$W/clone"; /bin/cp -c -R "$T" "$C"; chmod -R u+w "$C"
  echo "symlinks in the clone: $(find "$C" -type l | wc -l)"
  U="$(xcrun simctl list devices available -j | python3 -c 'import json,sys; d=json.load(sys.stdin)["devices"]; print(next(x["udid"] for k,v in d.items() if "iOS" in k for x in v if "iPhone" in x["name"]))')"
  xcrun simctl boot "$U" 2>/dev/null || true; xcrun simctl bootstatus "$U" -b > /dev/null
  xcrun simctl install "$U" "$C"
  local id; id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$C/Info.plist")"
  local P; P="$(xcrun simctl get_app_container "$U" "$id" app)"; echo "installed at $P"
  echo "symlinks in the installed app: $(find "$P" -type l | wc -l); dangling: $(find -L "$P" -type l | wc -l)"
  diff -r "$(ls -d "$W"/base/Payload/*.app)/Frameworks/App.framework" "$P/Frameworks/App.framework" > "$W/d2.txt" && say "installed App.framework equals base's, byte for byte" || { say "installed App.framework DIFFERS from base's"; head -20 "$W/d2.txt"; }
  diff -rq "$(ls -d "$W"/base/Payload/*.app)" "$P" | grep -v "_CodeSignature\|embedded\|Only in $P" | head -10 || true
  xcrun simctl launch "$U" "$id" && sleep 8 && xcrun simctl spawn "$U" launchctl list | grep -c "$id" | sed 's/^/running processes of the app: /' || true
  xcrun simctl shutdown "$U" || true
}
itest() { (cd "$HEAD/rules_flutter/e2e/integration_ios"; bazel --output_base="$RUNNER_TEMP/ob-it" test --repository_cache="$RUNNER_TEMP/rc" --disk_cache="$RUNNER_TEMP/dc" "${FAST[@]}" --color=no --curses=no --test_output=errors //:app_test) > "$OUT/itest.log" 2>&1 || { tail -80 "$OUT/itest.log"; return 1; }; grep -E "PASSED|FAILED|Executed" "$OUT/itest.log"; }
section hello hello
section install install hello
section itest itest
finish
