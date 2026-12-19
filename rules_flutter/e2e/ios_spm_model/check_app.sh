#!/usr/bin/env bash
# Checks of the built app (macOS; `bazel build //:app -c dbg --ios_multi_cpus=sim_arm64` ran before):
#   symbols   the linked binary holds FirebaseCore's symbols and both plugins' registration, and the
#             runner registers both plugins
#   bundles   the .app holds the resource bundles (names, and the privacy manifest in each) that stock's app
#             holds, for the packages both have: `e2e/ios_spm/expected_description.txt` is the oracle
#   closure   no compile, archive or link action belongs to a target outside the closure of the two plugins
#   actions   the count of actions of the app's configuration, per mnemonic, is within actions_budget.txt
#   build     builds the app into the shared disk cache (the one build of the spec from nothing)
#   again     the first build repeated, flags (the disk cache too) included, runs exactly one action
#   extension builds app_with_extension, checks PlugIns/notification_service.appex, bundles, -fapplication-extension, and single-config packages
#   start     the app starts on the simulator and stays up, and FirebaseCore answers
# Run it as `bazel run //:check_app -- <check>` (what e2e.yaml does: the e2e runner stages this directory in a
# temporary folder and starts only bazel) or by hand, `bash check_app.sh <check>`, from a checkout.
set -o errexit -o nounset -o pipefail
# `bazel run` starts the script in its runfiles and names the workspace in BUILD_WORKSPACE_DIRECTORY; by hand
# it is the directory of the script.
here="${BUILD_WORKSPACE_DIRECTORY:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
cd "$here"
# Stock's description: `bazel run` gives it as a runfile (the staged workspace has no `../ios_spm`), by hand it
# is the file beside this directory.
description="$here/../ios_spm/expected_description.txt"
if [ -n "${EXPECTED_DESCRIPTION:-}" ]; then
  for root in "${RUNFILES_DIR:-}" "${BASH_SOURCE[0]}.runfiles" "$0.runfiles"; do
    if [ -n "$root" ] && [ -f "$root/$EXPECTED_DESCRIPTION" ]; then description="$root/$EXPECTED_DESCRIPTION"; break; fi
  done
fi
# The output base of the build that made `bazel-bin`: a nested `bazel` must use it, not the default of this
# directory (under the e2e runner, a new folder per run, given to the bazel it starts with `--output_base`).
startup=()
if [ -L bazel-bin ]; then
  target="$(readlink bazel-bin)"
  case "$target" in
    */execroot/*) startup=("--output_base=${target%%/execroot/*}") ;;
  esac
fi
# Every build of the spec shares one disk cache in the run's temporary folder (`actions_check` uses the same),
# so only the first build runs every action.
disk_cache="${TMPDIR:-/tmp}"
disk_cache="${disk_cache%/}/swiftpm_disk_cache"
bzl() { bazel ${startup[@]+"${startup[@]}"} "$@"; }
flags=(-c dbg --ios_multi_cpus=sim_arm64)
work="$(mktemp -d)"
fail() { echo "FAIL: $*" >&2; exit 1; }
# The launch and liveness steps both simulator checks share: a runfile under `bazel run`, the file of the checkout by hand.
simctl_launch_sh="$here/../../tests/simctl_launch/simctl_launch.sh"
if [ -n "${SIMCTL_LAUNCH_SH:-}" ]; then
  for root in "${RUNFILES_DIR:-}" "${BASH_SOURCE[0]}.runfiles" "$0.runfiles"; do
    if [ -n "$root" ] && [ -f "$root/$SIMCTL_LAUNCH_SH" ]; then simctl_launch_sh="$root/$SIMCTL_LAUNCH_SH"; break; fi
  done
fi
[ -f "$simctl_launch_sh" ] || { echo "FAIL: no $simctl_launch_sh" >&2; exit 1; }
# shellcheck source=/dev/null
. "$simctl_launch_sh"
# A simulator that this check booted is shut down on every exit (`simctl_cleanup`); one that was on stays on.
trap 'simctl_cleanup; rm -rf "$work"' EXIT

unpack() {
  # Unpacked into a directory of its own: it is data, not code.
  # `bazel run` moved `bazel-bin` to its own configuration, so the build of `//:app` before it (nothing to do
  # but one action) puts `bazel-bin` back to the app's.
  bzl build //:app "${flags[@]}" --disk_cache="$disk_cache" > /dev/null 2>&1 || fail "bazel build //:app ${flags[*]} failed"
  local ipa=bazel-bin/app.ipa
  [ -f "$ipa" ] || fail "$ipa does not exist: build //:app with ${flags[*]} first"
  mkdir "$work/ipa" && unzip -q "$ipa" -d "$work/ipa"
  app="$work/ipa/Payload/app.app"
}

symbols() {
  unpack
  nm "$app/app" > "$work/nm.txt"
  strings -a "$app/app" > "$work/strings.txt"
  for symbol in '+[FIRApp configure]' 'FLTFirebaseCorePluginC8register4with' '+[FLTFirebaseMessagingPlugin registerWithRegistrar:]'; do
    grep -q -F -- "$symbol" "$work/nm.txt" || fail "the binary has no $symbol"
    echo "symbol $symbol"
  done
  # The Swift plugin's `register(with:)` is the mangled name above; the runner's registrant names both classes.
  for class in FLTFirebaseCorePlugin FLTFirebaseMessagingPlugin GeneratedPluginRegistrant; do
    grep -q -x -F -- "$class" "$work/strings.txt" || fail "the binary names no $class"
    echo "registrant names $class"
  done
}

bundles() {
  unpack
  # The oracle is stock's app, not our model: `../ios_spm/expected_description.txt` describes the build of
  # the same two plugins by Xcode (`flutter build ios`), which names a bundle `<package name>_<target>.bundle`,
  # the package's manifest name (`Firebase`, not the identity `firebase-ios-sdk`). Both apps have the same
  # packages of SwiftPM and the same two plugins; the other plugins of the stock app are left out: only the
  # bundles of a package of this model, and of a plugin's own package (`plugins.<name>.own`), are compared,
  # those of the description and those of this app.
  [ -f "$description" ] || fail "no $description"
  python3 -I - swiftpm_model.json > "$work/names.txt" << 'PY'
import json, sys
model = json.load(open(sys.argv[1]))
for package in model["packages"].values():
    print(package["name"])
for plugin in model["plugins"].values():
    if "own" in plugin:
        print(plugin["own"]["name"])
PY
  [ -s "$work/names.txt" ] || fail "the model has no package"
  # `restrict <name file>`: the lines (a bundle name, or a path of a file in one, first) of stdin that begin
  # with `<package name>_` of a package of the model.
  restrict() { awk 'NR == FNR { names[$0] = 1; next } { for (name in names) if (index($0, name "_") == 1) { print; break } }' "$work/names.txt" -; }
  # The description's bundles and the files of each (its privacy manifests: the only files of a bundle it lists).
  awk '/^## /{section = $0; next} section ~ /^## resource bundles/ {print}' "$description" | restrict | LC_ALL=C sort > "$work/stock_bundles.txt"
  awk '/^## /{section = $0; next} section ~ /^## privacy manifests/ {print}' "$description" | restrict | LC_ALL=C sort > "$work/stock_files.txt"
  [ -s "$work/stock_bundles.txt" ] || fail "the description has no bundle of a package of the model"
  # This app's.
  (cd "$app" && find . -maxdepth 1 -type d -name '*.bundle' | sed 's|^\./||') | restrict | LC_ALL=C sort > "$work/app_bundles.txt"
  (cd "$app" && find . -path './*.bundle/PrivacyInfo.xcprivacy' -type f | sed 's|^\./||' | while read -r f; do printf '%s\t%s\n' "$f" "$(shasum -a 256 "$f" | cut -d' ' -f1)"; done) | restrict | LC_ALL=C sort > "$work/app_files.txt"
  diff -u --label "stock: bundles of the packages of the model" --label "this app" "$work/stock_bundles.txt" "$work/app_bundles.txt" || fail "the bundles of this app are not those of stock's"
  diff -u --label "stock: privacy manifests of those bundles" --label "this app" "$work/stock_files.txt" "$work/app_files.txt" || fail "the files of the bundles of this app are not those of stock's"
  while read -r bundle; do
    [ -f "$app/$bundle/Info.plist" ] || fail "the app has no $bundle (with an Info.plist)"
    echo "bundle $bundle"
  done < "$work/stock_bundles.txt"
  echo "bundle files: $(wc -l < "$work/stock_files.txt" | tr -d ' ') privacy manifests, as stock's"
}

aquery_app() {
  bzl aquery 'deps(//:app)' "${flags[@]}" --output=text 2> /dev/null > "$work/aquery.txt"
  # One line per action of the app's own configuration: `<mnemonic> <target>`.
  awk 'BEGIN { RS = "\n\n" } /Configuration: ios_sim_arm64/ {
    target = ""; mnemonic = ""
    n = split($0, lines, "\n")
    for (i = 1; i <= n; i++) {
      if (lines[i] ~ /^  Target: /) target = substr(lines[i], 11)
      if (lines[i] ~ /^  Mnemonic: /) mnemonic = substr(lines[i], 13)
    }
    print mnemonic, target
  }' "$work/aquery.txt" > "$work/actions.txt"
}

closure() {
  aquery_app
  [ -s "$work/actions.txt" ] || fail "aquery found no action"
  # Which of the package targets the actions belong to.
  grep -E '^(ObjcCompile|CppCompile|SwiftCompile|CppArchive|ObjcLink) .*swift_' "$work/actions.txt" | sed -E 's/_[0-9a-f]{64}//; s/@@ai_rules_flutter\+\+flutter\+//' | awk '{print $2}' | sort -u > "$work/targets.txt"
  cat "$work/targets.txt"
  for target in FirebaseCore FirebaseCoreInternal FirebaseInstallations FirebaseMessaging GoogleDataTransport nanopb FBLPromises; do
    grep -q -- "$target" "$work/targets.txt" || fail "no action of $target, which the plugins reach"
  done
  # Targets of firebase-ios-sdk that the plugins do not reach: none builds.
  if grep -E 'Analytics|Firestore|FirebaseAuth|RemoteConfig|Database|Storage|Crashlytics|AppCheck|Functions|InAppMessaging|Performance|ABTesting|AppDistribution|Sessions' "$work/targets.txt"; then
    fail "an action belongs to a target outside the closure of the two plugins"
  fi
  echo "closure: $(wc -l < "$work/targets.txt" | tr -d ' ') targets of the packages, all reached by the two plugins"
}

actions() {
  aquery_app
  awk '{print $1}' "$work/actions.txt" | sort | uniq -c | awk '{print $2, $1}' | sort > "$work/counts.txt"
  cat "$work/counts.txt"
  status=0
  while read -r mnemonic budget; do
    count="$(awk -v m="$mnemonic" '$1 == m {print $2}' "$work/counts.txt")"
    count="${count:-0}"
    if [ "$count" -gt "$budget" ]; then
      echo "FAIL: $mnemonic has $count actions, more than the budget of $budget" >&2
      status=1
    fi
  done < <(grep -v -E '^\s*(#|$)' actions_budget.txt)
  [ "$status" = 0 ] || exit 1
  echo "every counted mnemonic is within actions_budget.txt"
}

build() {
  bzl build //:app "${flags[@]}" --disk_cache="$disk_cache" || fail "bazel build //:app ${flags[*]} failed"
}

# The build of `build`, again, with the same flags: nothing is left to do but the one action that links the result. The
# count is read from the nested build's own output (`bazel run //:check_app` prints "1 total action" for itself).
# AGAIN_DISK_CACHE=0 leaves `--disk_cache` out, to show that the check then fails (Bazel runs every action again).
again() {
  local cache=(--disk_cache="$disk_cache")
  [ "${AGAIN_DISK_CACHE:-1}" = 1 ] || cache=()
  bzl build //:app "${flags[@]}" ${cache[@]+"${cache[@]}"} > "$work/again.txt" 2>&1 || { tail -n 20 "$work/again.txt" >&2; fail "bazel build //:app ${flags[*]} failed"; }
  local line
  line="$(grep -E 'Build completed successfully, [0-9]+ total actions?' "$work/again.txt" | tail -1 || true)"
  [ "$line" = "INFO: Build completed successfully, 1 total action" ] || { echo "${line:-no 'Build completed' line}" >&2; fail "the same build again ran more than one action (flags: ${flags[*]} ${cache[*]-})"; }
  echo "the same build again: 1 action ran"
}

start() {
  unpack
  local device bundle_id
  device="$(xcrun simctl list devices available -j | python3 -I -c 'import json,sys; d=json.load(sys.stdin)["devices"]; print(next(x["udid"] for k in sorted(d, reverse=True) if "iOS" in k for x in d[k] if x["name"].startswith("iPhone")))')"
  bundle_id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")"
  simctl_boot "$device"
  simctl_install "$device" "$bundle_id" "$app"
  simctl_launch "$device" "$bundle_id" "$work/launch.txt"
  # FirebaseCore's own fact: its plugin's registration asks for the default options, and the app has no
  # GoogleService-Info.plist. Not any line of `[FirebaseCore]`: the messaging plugin makes it write another
  # (I-COR000005). Firebase writes its log from a queue of background priority, so on a busy host the line can come
  # minutes after the registration.
  local code='[FirebaseCore][I-COR000012]' found=1
  simctl_wait_for_log "$device" "$code" "$work/log.txt" || found=0
  [ "$found" = 0 ] || simctl_check_running "$bundle_id"
  xcrun simctl terminate "$device" "$bundle_id" || true
  if [ "$found" = 0 ]; then
    echo "lines of Firebase: $(grep -F '[com.google.firebase' "$work/log.txt.all" || echo none)" >&2
    # shellcheck disable=SC2154 # simctl_wait_for_log sets it
    fail "FirebaseCore did not answer: $simctl_log_why"
  fi
  echo "started and running; FirebaseCore answered:"
  grep -F "$code" "$work/log.txt" | head -1 | cut -c1-200
}

extension() {
  if ! bzl build //:app_with_extension "${flags[@]}" --disk_cache="$disk_cache" > "$work/ext_build.log" 2>&1; then
    tail -n 120 "$work/ext_build.log" >&2
    fail "bazel build //:app_with_extension ${flags[*]} failed"
  fi
  local ipa=bazel-bin/app_with_extension.ipa
  [ -f "$ipa" ] || fail "$ipa does not exist"
  mkdir "$work/ext_ipa" && unzip -q "$ipa" -d "$work/ext_ipa"
  local ext_app="$work/ext_ipa/Payload/app_with_extension.app"
  local appex="$ext_app/PlugIns/notification_service.appex"
  [ -f "$appex/notification_service" ] || fail "missing $appex/notification_service"
  echo "extension binary PlugIns/notification_service.appex/notification_service"

  nm "$appex/notification_service" > "$work/ext_nm.txt"
  grep -q -F -- 'FIRMessagingExtensionHelper' "$work/ext_nm.txt" || fail "extension binary has no FIRMessagingExtensionHelper"
  echo "extension links FirebaseMessaging"

  # Neither app nor extension links a duplicate dynamic copy of any package library.
  otool -L "$ext_app/app_with_extension" > "$work/app_otool.txt"
  otool -L "$appex/notification_service" > "$work/ext_otool.txt"
  if grep -E 'Firebase|GoogleUtilities|GoogleDataTransport|nanopb|Promises' "$work/app_otool.txt" "$work/ext_otool.txt"; then
    fail "unexpected dynamic SwiftPM framework linkage"
  fi

  # Resource bundles from FirebaseMessaging and its transitive dependencies must be in the .appex.
  for bundle in Firebase_FirebaseCore.bundle Firebase_FirebaseMessaging.bundle nanopb_nanopb.bundle Promises_FBLPromises.bundle; do
    [ -f "$appex/$bundle/Info.plist" ] || fail "extension missing resource bundle $bundle"
    echo "extension bundle $bundle"
  done

  # Each SwiftPM package target is compiled in only one configuration across app and extension.
  bzl aquery 'deps(//:app_with_extension)' "${flags[@]}" --output=text 2> /dev/null > "$work/ext_aquery.txt"
  python3 -I - "$work/ext_aquery.txt" << 'PY' || fail "duplicate package builds or missing -fapplication-extension"
import re, sys
blocks = open(sys.argv[1]).read().split("\n\n")
configs_by_target = {}
ext_link_has_flag = False
for block in blocks:
    m_target = re.search(r"^  Target: (.+)$", block, re.M)
    m_mnem = re.search(r"^  Mnemonic: (.+)$", block, re.M)
    m_cfg = re.search(r"^  Configuration: (.+)$", block, re.M)
    if not (m_target and m_mnem and m_cfg):
        continue
    target, mnem, cfg = m_target.group(1), m_mnem.group(1), m_cfg.group(1)
    if mnem in ("ObjcCompile", "CppCompile", "SwiftCompile", "CppArchive") and "swift_" in target:
        configs_by_target.setdefault(target, set()).add(cfg)
    if mnem == "ObjcLink" and target == "//:notification_service" and "-fapplication-extension" in block:
        ext_link_has_flag = True
dups = {t: sorted(cs) for t, cs in configs_by_target.items() if len(cs) > 1}
if dups:
    print("DUPLICATE package configurations:", dups, file=sys.stderr)
    sys.exit(1)
if not configs_by_target:
    print("no swift_ compile/archive actions found", file=sys.stderr)
    sys.exit(1)
if not ext_link_has_flag:
    print("missing -fapplication-extension on //:notification_service ObjcLink", file=sys.stderr)
    sys.exit(1)
print(f"single configuration for {len(configs_by_target)} SwiftPM targets; -fapplication-extension set on extension link")
PY
}

check="${1:?usage: check_app.sh symbols|bundles|closure|actions|build|again|extension|start}"
case "$check" in
  symbols | bundles | closure | actions | build | again | extension | start) "$check" ;;
  *) fail "unknown check $check (symbols|bundles|closure|actions|build|again|extension|start)" ;;
esac
