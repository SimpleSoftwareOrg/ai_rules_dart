#!/usr/bin/env bash
# Checks of the built apps (macOS; `bazel build //:app //:app_dev -c dbg --ios_multi_cpus=sim_arm64`, and for `device`
# `bazel build //:app_device -c opt --ios_multi_cpus=arm64`, ran before):
#   symbols   the linked binary holds firebase_core's SwiftPM code (FirebaseCore) and google_maps_flutter_ios's
#             pod code, and the registrant names both plugins; a plugin of the app that is neither fails
#             (the list is `.flutter-plugins-dependencies`)
#   closure   every compile action of a SwiftPM package belongs to a target firebase_core reaches
#   actions   the count of actions of the app's configuration, per mnemonic, is within actions_budget.txt
#   extension the app of the flavor `dev` holds the notification service extension, the extension has the code of its
#             pod and of its package, and no process of the app loads one class or Swift type twice
#   device    the same for the release app of a device; each FFI plugin's pod is a framework that exports its functions
#   start     the app of the flavor `dev` starts on the simulator, its own package and pods answer, and it stays up (the registrant runs
#             both plugins' registration first); its Dart code knows the flavor and reaches both FFI plugins
set -o errexit -o nounset -o pipefail
# Run as `bazel run //:check_app -- <check>`: the workspace is BUILD_WORKSPACE_DIRECTORY, and the nested `bazel aquery`
# uses the output base of the bazel that runs this (the script is in its execroot; `e2e_runner` sets one of its own).
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${BUILD_WORKSPACE_DIRECTORY:-$here}"
output_base="${here%%/execroot/*}"
[ "$output_base" != "$here" ] || output_base="$(bazel info output_base 2> /dev/null)"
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

unpack() { # unpack <app target> <configuration directories>
  # Unpacked into a directory of its own: it is data, not code.
  # The app of the build before it, which built it with `flags` (the `bazel-bin` link follows the last invocation,
  # which is this script's own `bazel run`; `bazel cquery` would run the analysis aspects, which this app has no config for).
  local ipa
  # shellcheck disable=SC2086 # the directories are a pattern
  ipa="$(ls -t "$output_base"/execroot/_main/bazel-out/$2/bin/"$1.ipa" 2> /dev/null | head -1 || true)"
  [ -n "$ipa" ] && [ -f "$ipa" ] || fail "no $1.ipa of $2 in $output_base: build //:$1 first"
  mkdir "$work/ipa" && unzip -q "$ipa" -d "$work/ipa"
  app="$work/ipa/Payload/$1.app"
}

# The Objective-C classes and Swift types each image of a process defines; one in two images is code linked twice.
# Not the types Swift imports from C (`$sSo`): each module that uses one describes it for itself.
once() { # once <what> <image>...
  local what="$1" image twice
  shift
  : > "$work/types.txt"
  for image in "$@"; do
    [ -f "$image" ] || fail "$what: no $image"
    { nm -U "$image" 2> /dev/null || true; } | awk '$NF ~ /^_OBJC_CLASS_\$_|^_\$s.*M[np]$/ && $NF !~ /^_\$sSo/ {print $NF}' | sort -u >> "$work/types.txt"
  done
  [ -s "$work/types.txt" ] || fail "$what: nm names no class and no Swift type"
  twice="$(sort "$work/types.txt" | uniq -d)"
  [ -z "$twice" ] || fail "$what: linked twice: $(head -5 <<< "$twice" | tr '\n' ' ')"
  echo "$what: $(wc -l < "$work/types.txt" | tr -d ' ') types in $# images, none twice"
}

embedded() { # embedded <app target>: the extension of the unpacked app, and no code twice
  local appex="$app/PlugIns/NotificationService.appex" images=("$app/$1") framework
  [ -f "$appex/NotificationService" ] || fail "no $appex/NotificationService"
  nm "$appex/NotificationService" > "$work/appex.txt"
  for symbol in '_$s10SwiftyJSON' '_$s11DequeModule'; do
    grep -q -F -- "$symbol" "$work/appex.txt" || fail "the extension has no $symbol"
    echo "the extension has $symbol"
  done
  if grep -q -F 'FGMGoogleMapsPlugin' "$work/appex.txt"; then fail "the extension has a plugin's code"; fi
  for framework in "$app"/Frameworks/*.framework; do
    images+=("$framework/$(basename "$framework" .framework)")
  done
  once "the app" "${images[@]}"
  images=("$appex/NotificationService")
  for framework in "$appex"/Frameworks/*.framework; do
    [ ! -d "$framework" ] || images+=("$framework/$(basename "$framework" .framework)")
  done
  once "the extension" "${images[@]}"
}

extension() {
  unpack app_dev 'ios_sim_arm64-dbg*'
  embedded app_dev
}

device() {
  unpack app_device 'ios_arm64-opt*'
  embedded app_device
  nm -gU "$app/Frameworks/sum_ffi.framework/sum_ffi" | grep -q ' _sum_ffi_sum$' || fail "sum_ffi.framework does not export sum_ffi_sum"
  echo "sum_ffi.framework exports sum_ffi_sum"
  nm -gU "$app/Frameworks/flutter_pty.framework/flutter_pty" | grep -q ' _pty_create$' || fail "flutter_pty.framework does not export pty_create"
  echo "flutter_pty.framework exports pty_create"
  [ "$(plutil -extract UIRequiredDeviceCapabilities json -o - "$app/Frameworks/sum_ffi.framework/Info.plist")" = '["arm64"]' ] || fail "the Info.plist of sum_ffi.framework has no UIRequiredDeviceCapabilities [arm64], as stock's has"
  echo "sum_ffi.framework requires arm64"
  if nm "$app/app_device" 2> /dev/null | grep -q ' _sum_ffi_sum$'; then fail "the app binary has sum_ffi's code too"; fi
}

symbols() {
  unpack app 'ios_sim_arm64-dbg*'
  nm "$app/app" > "$work/nm.txt"
  strings -a "$app/app" > "$work/strings.txt"
  for symbol in '+[FIRApp configure]' '+[FGMGoogleMapsPlugin registerWithRegistrar:]'; do
    grep -q -F -- "$symbol" "$work/nm.txt" "$work/strings.txt" || fail "the binary has no $symbol"
    echo "symbol $symbol"
  done
  # The plugins the app has on iOS, as pub resolved them: the list below must be the two checked here.
  python3 -I - .flutter-plugins-dependencies > "$work/plugins.txt" << 'PY'
import json, sys
for plugin in json.load(open(sys.argv[1]))["plugins"]["ios"]:
    print(plugin["name"])
PY
  [ -s "$work/plugins.txt" ] || fail "no plugin in .flutter-plugins-dependencies: run flutter pub get"
  for plugin in $(cat "$work/plugins.txt"); do
    case "$plugin" in firebase_core | flutter_pty | google_maps_flutter_ios | sum_ffi) echo "plugin $plugin" ;; *) fail "plugin $plugin is not checked here" ;; esac
  done
  for class in FLTFirebaseCorePlugin FGMGoogleMapsPlugin GeneratedPluginRegistrant; do
    grep -q -x -F -- "$class" "$work/strings.txt" || fail "the binary names no $class"
    echo "registrant names $class"
  done
}

aquery_app() {
  bazel --output_base="$output_base" aquery 'deps(//:app)' "${flags[@]}" --output=text 2> /dev/null > "$work/aquery.txt"
  # One line per action of the app's own configuration: `<mnemonic> <target>`.
  awk 'BEGIN { RS = "\n\n" } /Configuration: ios_sim_arm64/ {
    target = ""; mnemonic = ""
    n = split($0, lines, "\n")
    for (i = 1; i <= n; i++) {
      if (lines[i] ~ /^  Target: /) target = substr(lines[i], 11)
      if (lines[i] ~ /^  Mnemonic: /) mnemonic = substr(lines[i], 13)
    }
    # The modules of the Xcode SDK (the system_sdk repository of rules_swift) compile once per host Xcode: 24 module interface
    # actions with one Xcode, 44 with the next, whatever the app. They do not belong to the app, so they are not counted.
    if (target !~ /system_sdk/) print mnemonic, target
  }' "$work/aquery.txt" > "$work/actions.txt"
}

closure() {
  aquery_app
  [ -s "$work/actions.txt" ] || fail "aquery found no action"
  # Which of the package targets the actions belong to.
  grep -E '^(ObjcCompile|CppCompile|SwiftCompile|CppArchive|ObjcLink) .*swift_' "$work/actions.txt" | sed -E 's/_[0-9a-f]{64}//; s/@@ai_rules_flutter\+\+flutter\+//' | awk '{print $2}' | sort -u > "$work/targets.txt"
  cat "$work/targets.txt"
  for target in FirebaseCore FirebaseCoreInternal GoogleUtilities FBLPromises; do
    grep -q -- "$target" "$work/targets.txt" || fail "no action of $target, which the plugins reach"
  done
  # Targets of firebase-ios-sdk that the plugins do not reach: none builds.
  if grep -E 'Analytics|Firestore|FirebaseMessaging|FirebaseAuth|RemoteConfig|Database|Storage|Crashlytics|AppCheck|Functions|InAppMessaging|Performance|ABTesting|AppDistribution|Sessions' "$work/targets.txt"; then
    fail "an action belongs to a target outside the closure of firebase_core"
  fi
  echo "closure: $(wc -l < "$work/targets.txt" | tr -d ' ') targets of the packages, all reached by firebase_core"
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

start() {
  unpack app_dev 'ios_sim_arm64-dbg*'
  local device bundle_id
  device="$(xcrun simctl list devices available -j | python3 -I -c 'import json,sys; d=json.load(sys.stdin)["devices"]; print(next(x["udid"] for k in sorted(d, reverse=True) if "iOS" in k for x in d[k] if x["name"].startswith("iPhone")))')"
  bundle_id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")"
  simctl_boot "$device"
  simctl_install "$device" "$bundle_id" "$app"
  simctl_launch "$device" "$bundle_id" "$work/launch.txt"
  # The registration of FirebaseCore's plugin makes it write this line, as the app has no GoogleService-Info.plist
  # (see `start` of ../ios_spm_model/check_app.sh). The app is up from then on, however slow the host is.
  # The runner's own line comes before it: a package of the app's Xcode project and a pod of its directory answered.
  local found=1
  simctl_wait_for_log "$device" 'ios_mixed: package 3, local pod 42' "$work/own.txt" || found=0
  [ "$found" = 0 ] || simctl_wait_for_log "$device" '[FirebaseCore][I-COR000012]' "$work/log.txt" || found=0
  # `main` prints it: the flavor, a call into one FFI plugin and a function of the other.
  [ "$found" = 0 ] || simctl_wait_for_log "$device" 'ios_mixed: flavor dev, sum 42, pty true' "$work/dart.txt" || found=0
  [ "$found" = 0 ] || simctl_check_running "$bundle_id"
  xcrun simctl terminate "$device" "$bundle_id" || true
  # shellcheck disable=SC2154 # simctl_wait_for_log sets it
  [ "$found" = 1 ] || fail "the runner, FirebaseCore or the Dart code did not answer: $simctl_log_why"
  echo "the app's own package and local pod answered"
  echo "the Dart code has the flavor dev and both FFI plugins"
  echo "started and running 10 seconds after FirebaseCore answered"
}

"${1:?usage: bazel run //:check_app -- symbols|closure|actions|extension|device|start}"
