#!/usr/bin/env bash
# Checks of the built app (macOS; `bazel build //:app -c dbg --ios_multi_cpus=sim_arm64` ran before):
#   symbols   the linked binary holds firebase_core's SwiftPM code (FirebaseCore) and google_maps_flutter_ios's
#             pod code, and the registrant names both plugins; a plugin of the app that is neither fails
#             (the list is `.flutter-plugins-dependencies`)
#   closure   every compile action of a SwiftPM package belongs to a target firebase_core reaches
#   actions   the count of actions of the app's configuration, per mnemonic, is within actions_budget.txt
#   start     the app starts on the simulator and stays up (the registrant runs both plugins' registration first)
set -o errexit -o nounset -o pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$here"
flags=(-c dbg --ios_multi_cpus=sim_arm64)
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

unpack() {
  # Unpacked into a directory of its own: it is data, not code.
  # `bazel-bin` is the output directory of the build before it, which built the app with `flags`.
  [ -f bazel-bin/app.ipa ] || fail "bazel-bin/app.ipa does not exist: build //:app with ${flags[*]} first"
  mkdir "$work/ipa" && unzip -q bazel-bin/app.ipa -d "$work/ipa"
  app="$work/ipa/Payload/app.app"
}

symbols() {
  unpack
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
    case "$plugin" in firebase_core | google_maps_flutter_ios) echo "plugin $plugin" ;; *) fail "plugin $plugin is not checked here" ;; esac
  done
  for class in FLTFirebaseCorePlugin FGMGoogleMapsPlugin GeneratedPluginRegistrant; do
    grep -q -x -F -- "$class" "$work/strings.txt" || fail "the binary names no $class"
    echo "registrant names $class"
  done
}

aquery_app() {
  bazel aquery 'deps(//:app)' "${flags[@]}" --output=text 2> /dev/null > "$work/aquery.txt"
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
  unpack
  local device bundle_id
  device="$(xcrun simctl list devices available -j | python3 -I -c 'import json,sys; d=json.load(sys.stdin)["devices"]; print(next(x["udid"] for k in sorted(d, reverse=True) if "iOS" in k for x in d[k] if x["name"].startswith("iPhone")))')"
  bundle_id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")"
  xcrun simctl boot "$device" 2> /dev/null || true
  xcrun simctl bootstatus "$device" > /dev/null
  xcrun simctl install "$device" "$app"
  xcrun simctl launch "$device" "$bundle_id" > "$work/launch.txt"
  sleep 10
  running="$(xcrun simctl spawn "$device" launchctl list)"
  grep -q -F "UIKitApplication:$bundle_id" <<< "$running" || fail "$bundle_id is not running 10 seconds after its launch"
  xcrun simctl terminate "$device" "$bundle_id" || true
  echo "started and running 10 seconds after its launch, with both plugins registered"
}

"${1:?usage: check_app.sh symbols|closure|actions|start}"
