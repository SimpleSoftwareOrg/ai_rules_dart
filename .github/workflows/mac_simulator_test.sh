#!/usr/bin/env bash
# Tests of .github/scripts/mac_simulator.sh, mac_bin/xcrun and simulator_uninstall.sh with a fake `xcrun`, and the rules
# they serve: a job never stops or takes a simulator that is not its own, and never tests an app that an earlier install
# left.
set -o errexit -o nounset -o pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
script="$root/.github/scripts/mac_simulator.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
passed=0 failed=0
check() { # <what> <command...>
  local what="$1"
  shift
  if "$@"; then passed=$((passed + 1)); else echo "FAIL: $what"; failed=$((failed + 1)); fi
}
not() { ! "$@"; }

cat >"$tmp/xcrun" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
case "${2:-}" in
  list) if [ "${HANG:-}" = 1 ]; then exec sleep 30; fi; cat "$LISTING" ;;
  create) echo "${NEW_UDID-NEW-UDID}"; exit "${CREATE_RC:-0}" ;;
  shutdown | delete) exit "${REMOVE_RC:-0}" ;;
  uninstall)
    tries="$(grep -c ' uninstall ' "$CALLS")"
    if [ "$tries" -ge "${GONE_AT:-1}" ]; then echo '{"com.apple.Bridge": {}, "com.example.app.other": {}}' >"$APPS"; fi
    exit "${UNINSTALL_RC:-0}" ;;
  listapps) cat "$APPS"; exit "${LISTAPPS_RC:-0}" ;;
esac
FAKE
# The fake device answers in JSON; the real `plutil` (macOS only) is tried below.
printf '#!/bin/sh\nexec cat\n' >"$tmp/plutil"
chmod +x "$tmp/xcrun" "$tmp/plutil"
export APPS="$tmp/apps"
export REAL_XCRUN="$tmp/xcrun" CALLS="$tmp/calls" LISTING="$tmp/listing.json" GITHUB_ENV="$tmp/env" GITHUB_PATH="$tmp/path"
export GITHUB_RUN_ID=77 GITHUB_RUN_ATTEMPT=2
now="$(date +%s)"
listing() { # <jq filter>: the listing, changed
  jq -n --arg old "iPhone rules-ci-$((now - 7200))-1-1-swiftpm" --arg young "iPhone rules-ci-$((now - 600))-2-1-ios_pods" "$1"' {
    devices: {"iOS-27-2": [
      {name: "iPhone 18 Pro", udid: "SOMEBODYS", state: "Booted", isAvailable: true},
      {name: $old, udid: "LEFT-OVER", state: "Booted"}, {name: $young, udid: "RUNNING-JOB", state: "Booted"}]},
    runtimes: [
      {identifier: "iOS-9-3", version: "9.3", platform: "iOS", isAvailable: true, supportedDeviceTypes: [{productFamily: "iPhone", identifier: "old"}]},
      {identifier: "iOS-27-2", version: "27.2", platform: "iOS", isAvailable: true, supportedDeviceTypes: [{productFamily: "iPad", identifier: "iPad"}, {productFamily: "iPhone", identifier: "iPhone-18-Pro"}, {productFamily: "iPhone", identifier: "iPhone-17"}]},
      {identifier: "iOS-27-2-Duo", version: "27.2", platform: "iOS", isAvailable: true, supportedDeviceTypes: [{productFamily: "iPhone", identifier: "Duo"}]},
      {identifier: "iOS-28-0", version: "28.0", platform: "iOS", isAvailable: false, supportedDeviceTypes: [{productFamily: "iPhone", identifier: "x"}]},
      {identifier: "watchOS-30", version: "30.0", platform: "watchOS", isAvailable: true, supportedDeviceTypes: [{productFamily: "iPhone", identifier: "y"}]}]}' >"$LISTING"
}
run() { # <arguments>: runs the script with empty files; its exit code in $rc
  : >"$CALLS"; : >"$GITHUB_ENV"; : >"$GITHUB_PATH"; rc=0
  "$script" "$@" >"$tmp/out" 2>&1 || rc=$?
}

listing ""
run create swiftpm
check "create passes" [ "$rc" = 0 ]
check "the name is the job's and starts with iPhone, the newest iOS and its first iPhone are taken" grep -qE '^simctl create iPhone rules-ci-[0-9]+-77-2-swiftpm iPhone-18-Pro iOS-27-2$' "$CALLS"
check "the UDID goes to the next steps" grep -qx 'IOS_SIMULATOR_UDID=NEW-UDID' "$GITHUB_ENV"
check "the time limits go to the next steps" grep -qx "$root/.github/scripts/mac_bin" "$GITHUB_PATH"
check "the device of a job that died is deleted" grep -qx 'simctl delete LEFT-OVER' "$CALLS"
check "no other device is touched" not grep -qE 'SOMEBODYS|RUNNING-JOB| all$' "$CALLS"

CREATE_RC=1 run create swiftpm
check "create fails with simctl, and names no device" eval '[ "$rc" != 0 ] && [ ! -s "$GITHUB_ENV" ]'
listing ""
jq '.runtimes |= map(select(.platform != "iOS"))' "$LISTING" >"$tmp/none" && mv "$tmp/none" "$LISTING"
run create swiftpm
check "create fails without an iOS runtime" eval '[ "$rc" != 0 ] && ! grep -q "simctl create" "$CALLS"'

IOS_SIMULATOR_UDID=MINE run delete
check "delete removes the job's device and no other" eval '[ "$rc" = 0 ] && [ "$(sort "$CALLS" | tr "\n" ";")" = "simctl delete MINE;simctl shutdown MINE;" ]'
IOS_SIMULATOR_UDID=MINE REMOVE_RC=1 run delete
check "a device that stays does not fail the job" eval '[ "$rc" = 0 ] && grep -q "::warning" "$tmp/out"'
run delete
check "delete without a device does nothing" eval '[ "$rc" = 0 ] && [ ! -s "$CALLS" ]'

began=$SECONDS rc=0
HANG=1 SIMCTL_LIMIT=1 "$root/.github/scripts/mac_bin/xcrun" simctl list -j >/dev/null 2>&1 || rc=$?
check "a simctl that hangs is ended" eval '[ "$rc" != 0 ] && [ $((SECONDS - began)) -lt 10 ]'
: >"$CALLS"
"$root/.github/scripts/mac_bin/xcrun" --sdk iphoneos "--show sdk path"
check "other tools pass through" grep -qx -- '--sdk iphoneos --show sdk path' "$CALLS"

# What a tool sees that looks for a device itself.
listing ""
limited="$root/.github/scripts/mac_bin/xcrun"
seen="$(IOS_SIMULATOR_UDID=RUNNING-JOB "$limited" simctl list devices available -j | jq -r '[.devices[][].udid] | join(",")')"
check "a tool sees the job's own device only" [ "$seen" = RUNNING-JOB ]
check "the same for --json" eval '[ "$(IOS_SIMULATOR_UDID=RUNNING-JOB "$limited" simctl list --json | jq "[.devices[][]] | length")" = 1 ]'
check "the runtimes stay in the list" eval '[ "$(IOS_SIMULATOR_UDID=RUNNING-JOB "$limited" simctl list -j | jq ".runtimes | length")" = 5 ]'
check "no other device when the job's own is gone" eval '[ "$(IOS_SIMULATOR_UDID=GONE "$limited" simctl list -j | jq -c .devices)" = "{}" ]'
check "all devices without a device of the job's own" eval '[ "$("$limited" simctl list -j | jq "[.devices[][]] | length")" = 3 ]'

uninstall() { # runs simulator_uninstall.sh with the app installed; its exit code in $rc
  : >"$CALLS"
  echo '{"com.apple.Bridge": {}, "com.example.app": {}, "com.example.app.other": {}}' >"$APPS"
  rc=0
  PATH="$tmp:$PATH" RETRY_DELAY=0 "$root/.github/scripts/simulator_uninstall.sh" MINE com.example.app >"$tmp/out" 2>&1 || rc=$?
}
uninstall
check "an app that is gone passes, at the first try" eval '[ "$rc" = 0 ] && [ "$(grep -c uninstall "$CALLS")" = 1 ]'
GONE_AT=3 uninstall
check "an uninstall that works at the third try passes" [ "$rc" = 0 ]
GONE_AT=9 uninstall
check "an app that stays fails, though uninstall exits 0" eval '[ "$rc" = 1 ] && grep -q "::error::.*still there" "$tmp/out"'
GONE_AT=9 UNINSTALL_RC=149 uninstall
check "a refused uninstall fails" [ "$rc" = 1 ]
LISTAPPS_RC=149 uninstall
check "a device that does not answer is no proof" eval '[ "$rc" = 1 ] && grep -q "did not list" "$tmp/out"'
if [ "$(uname)" = Darwin ]; then
  ids="$(printf '{\n    "com.apple.Bridge" =     {\n        ApplicationType = System;\n    };\n    single =     {\n    };\n}\n' | /usr/bin/plutil -convert json -o - - | jq -r 'keys[]' | tr '\n' ' ')"
  check "the real plutil reads the form that listapps prints" [ "$ids" = "com.apple.Bridge single " ]
fi

# In the workflows and what they run: nothing for all devices, and a device is looked for only without the job's own.
# `git --no-pager`: prek runs a hook on a terminal, where `git grep` starts a pager that waits for a key (every
# pre-commit job hung on it until its timeout, 2026-12-15).
cd "$root"
check "no simctl call is for all devices" not git --no-pager grep -nE 'simctl.*(shutdown|erase|delete) +all' -- .github rules_flutter rules_dart ':!*.md' ':!.github/workflows/mac_simulator_test.sh' ':!.github/scripts/mac_simulator.sh'
check "a step that looks for a device takes the job's own first" not eval \
  "git grep -n 'simctl list devices available -j' -- .github/workflows ':!.github/workflows/mac_simulator_test.sh' | grep -v 'IOS_SIMULATOR_UDID:-'"
# simulator_uninstall.sh is the only way to remove an app, and stands before each install.
check "no step removes an app without the proof" not git --no-pager grep -nE 'simctl uninstall' -- .github/workflows ':!.github/workflows/mac_simulator_test.sh'
check "each install comes after it" eval \
  '[ "$(grep -cE "xcrun simctl install " .github/workflows/flutter-full.yaml)" = "$(grep -cE "simulator_uninstall\.sh.* \|\| exit 1$" .github/workflows/flutter-full.yaml)" ]'

# The legs of the Mac mini's own run take a job of their own, self-hosted only, in a group of their own: in the hosted
# pool's groups a leg waited for another run's hosted job while the Mac was idle (2026-12-15).
job() { awk -v n="  $1:" '$0 == n {f=1; print; next} f && /^  [A-Za-z0-9_-]+:$/ {exit} f {print}' .github/workflows/flutter-full.yaml; }
has() { local j; j="$(job "$1")"; shift; grep -q "$@" <<< "$j"; } # has <job> <grep args>: no early pipe exit under pipefail
mac_labels="    runs-on: \${{ fromJSON('[\"self-hosted\",\"macOS\",\"ARM64\",\"ai-rules-mac\"]') }}"
check "the Mac's legs run in e2e-macos-self, only for the input mac" has e2e-macos-self -x "    if: needs.dedupe.outputs.count != '0' && inputs.mac"
check "e2e-macos-self runs on the Mac mini only" has e2e-macos-self -xF "$mac_labels"
check "e2e-macos-self has a group of its own" eval \
  '[ "$(job e2e-macos-self | sed -n "s/^      group: //p")" = mac-mini-legs ] && [ "$(grep -c "group: mac-mini-legs" .github/workflows/flutter-full.yaml)" = 1 ]'
check "e2e-macos-self runs the same steps" has e2e-macos-self -x "    steps: \*macos-steps"
check "e2e-macos leaves the Mac's run to it" has e2e-macos -E "^    if: .* && !inputs\.mac$"
check "e2e-macos never names the Mac's input in runs-on" not has e2e-macos -E "^    runs-on: .*inputs\.mac"
check "the conclusion waits for it" has conclusion -E "^    needs: \[.*e2e-macos-self.*\]"

# A leftover device is removed at the next job's start once it is older than any job on the Mac: only core legs run
# there, one at a time.
max_age="$(sed -n 's/^MAX_AGE="\${MAX_AGE:-\([0-9]*\)}"$/\1/p' .github/scripts/mac_simulator.sh)"
core_limit="$(grep -oE '"tier":"core".*"timeout":[0-9]+' .github/workflows/flutter-full.yaml | grep -oE '[0-9]+$' | sort -n | tail -1)"
# The watcher's ready step is the last setup step of the Mac's legs, after its simulator and caches and before any
# Bazel call, and after #882's Xcode refresh (the warm tree's output bases must be configured for this Xcode);
# e2e-macos-self runs the same steps.
ready_fits() { # each job read once into a variable: no early pipe exit under pipefail
  local ready macos self steps at_ready at_create at_caches at_xcode at_bazel
  ready="$(job mac | sed -n 's/^          READY_STEP: //p')"
  macos="$(job e2e-macos)"
  self="$(job e2e-macos-self)"
  steps="$(grep -n -- '^      - name: \|mac_simulator.sh create' <<<"$macos")"
  at_ready="$(grep -F -- "- name: $ready" <<<"$steps" | cut -d: -f1)"
  at_create="$(grep -F -- 'mac_simulator.sh create' <<<"$steps" | cut -d: -f1)"
  at_caches="$(grep -F -- "- name: Use the Mac mini's own caches" <<<"$steps" | cut -d: -f1)"
  at_xcode="$(grep -F -- "- name: Configure Xcode again when it changed (Mac mini)" <<<"$steps" | cut -d: -f1)"
  at_bazel="$(grep -nE '^ +[^#]*\bbazel (test|build|run|query|aquery|fetch)\b' <<<"$macos" | sed -n 1p | cut -d: -f1)"
  [ "$ready" = "Warm tree (Mac mini)" ] && [ "$(grep -cF -- "- name: $ready" <<<"$steps")" = 1 ] &&
    [ "$at_create" -lt "$at_ready" ] && [ "$at_caches" -lt "$at_ready" ] && [ "$at_xcode" -lt "$at_ready" ] &&
    [ "$at_ready" -lt "$at_bazel" ] &&
    grep -qx '    steps: \*macos-steps' <<<"$self" && grep -qx '    steps: &macos-steps' <<<"$macos"
}
check "the watcher's ready step ends the Mac's setup, in both macOS jobs" ready_fits

# The watcher waits for nobody: its group is its own, in this workflow and every other.
own_group() { [ "$(job mac | sed -n "s/^      group: //p")" = rb-misc-mac-watch ] && [ "$(cat .github/workflows/*.yaml | grep -c "group: rb-misc-mac-watch$")" = 1 ]; }
check "the mac job has a group of its own" own_group
age_fits() { [ -n "$max_age" ] && [ -n "$core_limit" ] && [ "$max_age" -gt $((core_limit * 60)) ] && [ "$max_age" -lt 7200 ]; }
check "MAX_AGE is over the longest core leg ($core_limit min) and under 2 h" age_fits

echo "mac_simulator_test: $passed passed, $failed failed"
[ "$failed" = 0 ]
