#!/usr/bin/env bash
# The simulator of one job on the Mac mini. That machine is shared: agents and other jobs have devices on it, so a job
# uses only a device of its own and never `shutdown all`. mac_simulator_test.sh tests this file.
#
#   create <label>  makes a device with a unique name and gives the next steps IOS_SIMULATOR_UDID, and
#                   .github/scripts/mac_bin first on PATH (time limits; no tool sees another device)
#   delete          removes it; safe when there is none
#
# A job whose Mac died never deletes its device: `create`, at the start of every job on the Mac, removes devices of this
# script that are older than MAX_AGE seconds. No job here lives that long: only core legs run on the Mac, each with a
# limit of 75 minutes (mac_simulator_test.sh checks that against flutter-full.yaml), and they run one at a time.
set -o errexit -o nounset -o pipefail

bin="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/mac_bin"
PATH="$bin:$PATH"
# Tools that look for a device go by `iPhone` at the start of the name.
prefix='iPhone rules-ci-'
MAX_AGE="${MAX_AGE:-5400}"

remove() { # <udid>: a device that cannot be removed does not fail the job
  xcrun simctl shutdown "$1" >/dev/null 2>&1 || true
  xcrun simctl delete "$1" || echo "::warning title=Simulator::the device $1 could not be deleted"
}

create() { # <label>
  local now old name runtime type udid listing
  now="$(date +%s)"
  listing="$(SIMCTL_LIMIT=60 xcrun simctl list -j)"
  # `iPhone rules-ci-<seconds>-...`: the age is in the name.
  old="$(jq -r --arg prefix "$prefix" --argjson before "$((now - MAX_AGE))" '
    .devices[][] | select(.name | startswith($prefix))
    | select((.name | ltrimstr($prefix) | split("-")[0] | tonumber? // 0) < $before) | .udid' <<<"$listing")"
  for udid in $old; do
    echo "removing the device $udid of a job that did not end"
    remove "$udid"
  done
  # The newest iOS, and of two runtimes of one version the one for more devices (one is for a single model); the first
  # iPhone it lists.
  read -r runtime type < <(jq -r '
    [.runtimes[] | select(.isAvailable and .platform == "iOS")
     | . + {iphones: [.supportedDeviceTypes[] | select(.productFamily == "iPhone")]} | select(.iphones != [])]
    | max_by([(.version | split(".") | map(tonumber)), (.iphones | length)])
    | select(. != null) | "\(.identifier) \(.iphones[0].identifier)"' <<<"$listing") || {
    echo "::error::no available iOS runtime with an iPhone"
    return 1
  }
  name="$prefix$now-${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}-$1"
  udid="$(SIMCTL_LIMIT=60 xcrun simctl create "$name" "$type" "$runtime")"
  echo "created $name ($udid): $type, $runtime"
  echo "IOS_SIMULATOR_UDID=$udid" >>"$GITHUB_ENV"
  echo "$bin" >>"$GITHUB_PATH"
}

case "${1:-}" in
  create) create "${2:?label}" ;;
  delete) if [ -n "${IOS_SIMULATOR_UDID:-}" ]; then remove "$IOS_SIMULATOR_UDID"; fi ;;
  *) echo "usage: mac_simulator.sh create <label> | delete" >&2; exit 2 ;;
esac
