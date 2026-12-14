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

# Installs the app from nothing, and compares what the device then holds with it. Over an installed app `simctl
# install` keeps every file whose size and date did not change, and all files of an .ipa of Bazel have one date
# (1980-01-01): the device would run an old binary, and `simctl install` exits 0. $1 device, $2 bundle id, $3 app.
simctl_install() {
  local installed
  # It may not be there; if it stays for another reason, the comparison fails.
  xcrun simctl uninstall "$1" "$2" > /dev/null 2>&1 || true
  xcrun simctl install "$1" "$3"
  installed="$(xcrun simctl get_app_container "$1" "$2" app)"
  diff -rq "$3" "$installed" >&2 || fail "the device does not hold the files of $3 after its install"
}

# Launches the app on a booted simulator. `simctl bootstatus` returns before SpringBoard can launch apps, so on a
# device that has just booted the first `simctl launch` can fail ("No such process", "did not return a process
# handle"). Retries up to SIMCTL_LAUNCH_TRIES times (5), SIMCTL_LAUNCH_DELAY seconds apart (3), printing each failure
# with simctl's message. $1 device, $2 bundle id, $3 file for simctl's output of the launch that worked.
# Sets `simctl_launch_time` (the host's clock, the format of `log show --start`) just before the first try, so that
# `simctl_wait_for_log` looks from the launch and not from the time of its query. Not before each try: a try that
# fails with "No such process" can have started the app all the same, the next one then finds it running, and what the
# app wrote once at its start is older than that next try.
# Sets `simctl_app_pid` (a process of the simulator is a process of the host) and `simctl_launched_at` (`SECONDS` at
# the end of the try that worked) for the steps below, and `simctl_up_at`, when the app was first known to be up: the
# launch, until `simctl_wait_for_log` finds its line.
simctl_launch_time=""
simctl_app_pid=""
simctl_launched_at=0
simctl_up_at=0
simctl_launch() {
  local device="$1" bundle_id="$2" out="$3" tries="${SIMCTL_LAUNCH_TRIES:-5}" delay="${SIMCTL_LAUNCH_DELAY:-3}" try
  simctl_launch_time="$(date '+%Y-%m-%d %H:%M:%S')"
  for ((try = 1; try <= tries; try++)); do
    if xcrun simctl launch "$device" "$bundle_id" > "$out" 2> "$out.err"; then
      simctl_launched_at=$SECONDS
      simctl_up_at=$SECONDS
      simctl_app_pid="$(sed -n "s/^$bundle_id: \([0-9][0-9]*\)\$/\1/p" "$out")"
      [ -n "$simctl_app_pid" ] || fail "simctl launch $bundle_id printed no process id: $(tr '\n' ' ' < "$out")"
      return 0
    fi
    echo "simctl launch failed (try $try of $tries): $(tr '\n' ' ' < "$out.err")" >&2
    [ "$try" -ge "$tries" ] || sleep "$delay"
  done
  fail "simctl launch $bundle_id failed $tries times: $(tr '\n' ' ' < "$out.err")"
}

# Whether the app that `simctl_launch` started is running.
simctl_app_runs() { kill -0 "$simctl_app_pid" 2> /dev/null; }

# The app must still be running SIMCTL_SETTLE seconds (10) after its launch, or after its line when
# `simctl_wait_for_log` ran: on a busy host an app can need most of 10 seconds to start, and a crash soon after that
# must count. $1 bundle id.
simctl_check_running() {
  local bundle_id="$1" left=$((${SIMCTL_SETTLE:-10} - (SECONDS - simctl_up_at)))
  [ "$left" -le 0 ] || sleep "$left"
  simctl_app_runs || fail "$bundle_id (pid $simctl_app_pid) is not running $((SECONDS - simctl_launched_at)) s after its launch"
}

# What the app that `simctl_launch` started wrote to the unified log since the launch. $1 device, $2 file for the lines
# ($2.err for the messages of `log`), $3 more of the predicate. By process id, not by name: another app on the device
# can have the same name. A query that hangs is stopped after SIMCTL_LOG_QUERY_LIMIT seconds (120); macOS has no
# `timeout`, and the alarm outlives the `exec`.
simctl_log_show() {
  local limit="${SIMCTL_LOG_QUERY_LIMIT:-120}"
  perl -e 'alarm shift; exec @ARGV or die "$ARGV[0]: $!\n"' "$limit" \
    xcrun simctl spawn "$1" log show --start "$simctl_launch_time" --style compact \
    --predicate "processIdentifier == $simctl_app_pid${3:-}" > "$2" 2> "$2.err" ||
    [ $? -ne 142 ] || echo "a log query was stopped after $limit s" >&2
}

# Waits for the log line of the app that holds $2 (a fixed string), in the unified log since its launch
# (`simctl_launch` must have run): asks every SIMCTL_LOG_DELAY seconds (5) until the line is there, the app is gone, or
# SIMCTL_LOG_DEADLINE seconds (600) have passed since the launch. A number of queries is no limit to use: how long a
# line takes depends on the load of the host (a library may write it from a background queue, which a busy host runs
# last). $1 device, $2 text, $3 file for the answer of the last query.
# Returns 1 without the line, and then `simctl_log_why` says how long it waited, whether the app was running and how
# much it logged; $3.all holds everything the app logged since the launch, its first and last lines are printed.
simctl_log_why=""
simctl_wait_for_log() {
  local device="$1" text="$2" out="$3" deadline="${SIMCTL_LOG_DEADLINE:-600}" delay="${SIMCTL_LOG_DELAY:-5}"
  local try began waited runs lines
  [ -n "$simctl_launch_time" ] || fail "simctl_wait_for_log ran before simctl_launch"
  for ((try = 1; ; try++)); do
    began=$SECONDS
    # Asked before the query: a line that the app wrote before it went is then in the answer.
    runs="running"
    simctl_app_runs || runs="gone"
    simctl_log_show "$device" "$out" " AND eventMessage CONTAINS \"$text\""
    waited=$((SECONDS - simctl_launched_at))
    echo "log query $try (since $simctl_launch_time) took $((SECONDS - began)) s, $waited s after the launch" >&2
    if grep -q -F "$text" "$out"; then
      simctl_up_at=$SECONDS
      return 0
    fi
    [ "$runs" = running ] && [ "$waited" -lt "$deadline" ] || break
    sleep "$delay"
  done
  # Everything the app logged since its launch, to tell "it did not run" from "the log is slow".
  simctl_log_show "$device" "$out.all"
  lines="$(grep -c -F "[$simctl_app_pid:" "$out.all" || true)"
  echo "first lines of the log since the launch ($simctl_launch_time):" >&2
  head -n 20 "$out.all" >&2
  echo "last lines:" >&2
  tail -n 5 "$out.all" "$out.err" "$out.all.err" >&2
  # shellcheck disable=SC2034 # the caller reads it
  simctl_log_why="no log line with '$text' $waited s after the launch at $simctl_launch_time ($try queries, deadline $deadline s); the app (pid $simctl_app_pid) was $runs and had logged $lines lines"
  return 1
}
