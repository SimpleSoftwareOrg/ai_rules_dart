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
# Sets `simctl_launch_time` (the host's clock, the format of `log show --start`) just before the first try, so that
# `simctl_log_since_launch` looks from the launch and not from the time of its query. Not before each try: a try that
# fails with "No such process" can have started the app all the same, the next one then finds it running, and what the
# app wrote once at its start is older than that next try.
simctl_launch_time=""
simctl_launch() {
  local device="$1" bundle_id="$2" out="$3" tries="${SIMCTL_LAUNCH_TRIES:-5}" delay="${SIMCTL_LAUNCH_DELAY:-3}" try
  simctl_launch_time="$(date '+%Y-%m-%d %H:%M:%S')"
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

# Looks for the log line of the app that holds $3 (a fixed string) in the unified log since its launch (`simctl_launch`
# must have run). Asks up to SIMCTL_LOG_TRIES times (4), SIMCTL_LOG_DELAY seconds apart (5), as the log of a device
# that has just booted may not hold the line yet; the window starts at the launch, so a slow device does not lose a
# line that was written once. $1 device, $2 process name, $3 text, $4 file for the answer of the last query.
# Prints how long each query took; returns 1 when no query found the line.
simctl_log_since_launch() {
  local device="$1" process="$2" text="$3" out="$4" tries="${SIMCTL_LOG_TRIES:-4}" delay="${SIMCTL_LOG_DELAY:-5}" try began
  [ -n "$simctl_launch_time" ] || fail "simctl_log_since_launch ran before simctl_launch"
  for ((try = 1; try <= tries; try++)); do
    began=$SECONDS
    xcrun simctl spawn "$device" log show --start "$simctl_launch_time" --style compact \
      --predicate "process == \"$process\" AND eventMessage CONTAINS \"$text\"" > "$out" 2> "$out.err" || true
    echo "log query $try of $tries (since $simctl_launch_time) took $((SECONDS - began)) s" >&2
    grep -q -F "$text" "$out" && return 0
    [ "$try" -ge "$tries" ] || sleep "$delay"
  done
  return 1
}
