# Waits of the app launches in flutter-full.yaml, sourced by its launch steps: for an event, never a fixed time.
# Fixed sleeps cost most of a launch (ios_pods' launch step 103 s with them, 29 s with these waits on the Mac mini,
# 2026-12-14). launch_wait_test.sh tests this file.

# wait_until <seconds> <command...>: runs the command every LAUNCH_POLL seconds (0.5) until it passes (return 0) or the
# time is up (return 1).
wait_until() {
  local end=$((SECONDS + $1))
  shift
  until "$@"; do
    [ "$SECONDS" -lt "$end" ] || return 1
    sleep "${LAUNCH_POLL:-0.5}"
  done
}

# stream_started <file>: `log stream` prints its banner when it reads; lines before that are lost.
stream_started() { grep -a -q '^Filtering the log data' "$1"; }

# app_done <marker> <files...>: the app printed `<marker> done`.
app_done() {
  local marker="$1"
  shift
  grep -a -q -F "$marker done" "$@" 2> /dev/null
}

# wait_for_app <marker> <udid> <bundle id> <console pid> <console> <stream>: until the app printed `<marker> done`, or it
# is gone (its console closed and launchd lists it no more, looked at from LAUNCH_LOOK_AFTER s on, 30), at most LAUNCH_DEADLINE seconds
# (180). Then until the stream has the line too, at most 5 s more: the console may be first. Returns 0 with the line,
# 1 without it, and says why.
wait_for_app() {
  local marker="$1" udid="$2" bundle_id="$3" console_pid="$4" console="$5" stream="$6"
  local began=$SECONDS deadline="${LAUNCH_DEADLINE:-180}" next_look=$((SECONDS + ${LAUNCH_LOOK_AFTER:-30}))
  until app_done "$marker" "$console" "$stream"; do
    if [ "$SECONDS" -ge "$next_look" ]; then
      next_look=$((SECONDS + 2))
      if ! kill -0 "$console_pid" 2> /dev/null &&
        ! xcrun simctl spawn "$udid" launchctl list 2> /dev/null | grep -q -F "$bundle_id"; then
        echo "the app exited $((SECONDS - began)) s after its launch without '$marker done'"
        return 1
      fi
    fi
    if [ $((SECONDS - began)) -ge "$deadline" ]; then
      echo "no '$marker done' $deadline s after the launch; the app was still running"
      return 1
    fi
    sleep "${LAUNCH_POLL:-0.5}"
  done
  wait_until 5 app_done "$marker" "$stream" || echo "the console has '$marker done', the stream not after 5 s more"
  return 0
}

# stop_all <pids...>: TERM, then KILL whatever is left 2 s later. No `wait`: a process that ignores both would hold the
# step until the job's timeout.
stop_all() {
  local pid
  kill "$@" 2> /dev/null
  for pid in "$@"; do
    wait_until 2 eval "! kill -0 $pid 2> /dev/null" || kill -9 "$pid" 2> /dev/null
  done
  return 0
}

# wait_for_crash_report <marker> <console> <stream> <since file>: a crash leaves its report on the host a few seconds
# later. Waits up to LAUNCH_CRASH_WAIT seconds (10) for one newer than <since file>, but only when the app did not print `<marker> done`.
wait_for_crash_report() {
  app_done "$1" "$2" "$3" && return 0
  wait_until "${LAUNCH_CRASH_WAIT:-10}" eval "[ -n \"\$(find \"\$HOME/Library/Logs/DiagnosticReports\" -type f -newer \"$4\" 2> /dev/null | head -1)\" ]" ||
    true
}
