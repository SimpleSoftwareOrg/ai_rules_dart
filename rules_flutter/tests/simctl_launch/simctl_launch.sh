# Sourced by the `check_app.sh` of `e2e/ios_spm_model` and `e2e/ios_mixed` (a runfile of their `//:check_app`).
# The caller defines `fail`.

# Boots the device if it is off, and remembers that this check did. $1 device. `simctl_cleanup` (put it in the EXIT
# trap of the check) shuts down a device that `simctl_boot` booted, on every exit; a device that was already on stays on.
simctl_booted_by_us=""
simctl_boot() {
  local device="$1"
  if ! xcrun simctl list devices | grep -F "$device" | grep -q -F '(Booted)'; then
    simctl_booted_by_us="$device"
  fi
  xcrun simctl boot "$device" 2> /dev/null || true
  xcrun simctl bootstatus "$device" > /dev/null
}

simctl_cleanup() {
  [ -z "$simctl_booted_by_us" ] || xcrun simctl shutdown "$simctl_booted_by_us" > /dev/null 2>&1 || true
}

# Launches the app on a booted simulator. `simctl bootstatus` returns before SpringBoard can launch apps, so on a
# device that has just booted the first `simctl launch` can fail ("No such process", "did not return a process
# handle"). Retries up to SIMCTL_LAUNCH_TRIES times (5), SIMCTL_LAUNCH_DELAY seconds apart (3), printing each failure
# with simctl's message. $1 device, $2 bundle id, $3 file for simctl's output of the launch that worked.
simctl_launch() {
  local device="$1" bundle_id="$2" out="$3" tries="${SIMCTL_LAUNCH_TRIES:-5}" delay="${SIMCTL_LAUNCH_DELAY:-3}" try
  for ((try = 1; try <= tries; try++)); do
    if xcrun simctl launch "$device" "$bundle_id" > "$out" 2> "$out.err"; then
      return 0
    fi
    echo "simctl launch failed (try $try of $tries): $(tr '\n' ' ' < "$out.err")" >&2
    [ "$try" -ge "$tries" ] || sleep "$delay"
  done
  fail "simctl launch $bundle_id failed $tries times: $(tr '\n' ' ' < "$out.err")"
}

# The app must still be running SIMCTL_SETTLE seconds (10) after its launch. $1 device, $2 bundle id.
simctl_check_running() {
  local device="$1" bundle_id="$2" running
  sleep "${SIMCTL_SETTLE:-10}"
  running="$(xcrun simctl spawn "$device" launchctl list)"
  grep -q -F "UIKitApplication:$bundle_id" <<< "$running" || fail "$bundle_id is not running 10 seconds after its launch"
}
