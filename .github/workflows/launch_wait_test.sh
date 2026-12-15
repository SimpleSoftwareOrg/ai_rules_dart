#!/usr/bin/env bash
# Tests of .github/scripts/launch_wait.sh with fake processes and a fake `xcrun`, and that the launch steps of
# flutter-full.yaml use it instead of fixed sleeps.
set -o nounset -o pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'kill $(jobs -p) 2> /dev/null; rm -rf "$tmp"' EXIT
# shellcheck source=../scripts/launch_wait.sh
. "$root/.github/scripts/launch_wait.sh"
passed=0 failed=0
check() { # <what> <command...>
  local what="$1"
  shift
  if "$@"; then passed=$((passed + 1)); else echo "FAIL: $what"; failed=$((failed + 1)); fi
}
took() { [ $((SECONDS - began)) -ge "$1" ] && [ $((SECONDS - began)) -le "$2" ]; }
printf '#!/bin/sh\ncat "%s/launchctl" 2>/dev/null\n' "$tmp" >"$tmp/xcrun"
chmod +x "$tmp/xcrun"
export PATH="$tmp:$PATH" LAUNCH_POLL=0.1

later() { (sleep "$1" && printf '%s\n' "$2" >>"$3") & } # later <seconds> <line> <file>

: >"$tmp/stream"
later 1 'Filtering the log data using "process == 1"' "$tmp/stream"
began=$SECONDS
check "the stream's banner ends the wait" eval 'wait_until 20 stream_started "$tmp/stream" && took 0 3'
: >"$tmp/quiet"
began=$SECONDS
check "a stream without banner fails at the deadline" eval '! wait_until 1 stream_started "$tmp/quiet" && took 1 3'

: >"$tmp/console" && : >"$tmp/stream"
sleep 60 & app=$!
later 1 'flutter: rdf-pods done' "$tmp/console"
later 2 'flutter: rdf-pods done' "$tmp/stream"
began=$SECONDS
check "the line in console and stream ends the wait" eval 'wait_for_app rdf-pods U B $app "$tmp/console" "$tmp/stream" >"$tmp/out" && took 0 4 && [ ! -s "$tmp/out" ]'
: >"$tmp/stream"
began=$SECONDS
check "the line in the console only: 5 s more for the stream" eval 'wait_for_app rdf-pods U B $app "$tmp/console" "$tmp/stream" >"$tmp/out" && took 5 7 && grep -q "stream not" "$tmp/out"'
: >"$tmp/console"
began=$SECONDS
check "the deadline, the app running" eval '! LAUNCH_DEADLINE=2 wait_for_app rdf-pods U B $app "$tmp/console" "$tmp/stream" >"$tmp/out" && took 2 4 && grep -q "still running" "$tmp/out"'
echo B >"$tmp/launchctl"
began=$SECONDS
: >"$tmp/launchctl"
check "launchd lists the app no more but its console is open: waits" eval '! LAUNCH_DEADLINE=2 LAUNCH_LOOK_AFTER=0 wait_for_app rdf-pods U B $app "$tmp/console" "$tmp/stream" >"$tmp/out" && grep -q "still running" "$tmp/out"'
echo B >"$tmp/launchctl"
dead=99999
began=$SECONDS
check "the console gone but launchd lists the app: waits" eval '! LAUNCH_DEADLINE=2 LAUNCH_LOOK_AFTER=0 wait_for_app rdf-pods U B $dead "$tmp/console" "$tmp/stream" >"$tmp/out" && grep -q "still running" "$tmp/out"'
: >"$tmp/launchctl"
began=$SECONDS
check "the app gone: ends without the deadline" eval '! LAUNCH_LOOK_AFTER=1 wait_for_app rdf-pods U B $dead "$tmp/console" "$tmp/stream" >"$tmp/out" && took 1 3 && grep -q "exited" "$tmp/out"'
check "another marker is not the line" eval 'echo "flutter: rdf-path done" >"$tmp/console"; ! LAUNCH_DEADLINE=1 wait_for_app rdf-pods U B $app "$tmp/console" "$tmp/stream" >/dev/null'

bash -c 'trap "" TERM; sleep 60' & stubborn=$!
sleep 0.3
began=$SECONDS
stop_all "$app" "$stubborn"
sleep 0.3
check "stop_all ends a process that ignores TERM, in about 2 s" eval '! kill -0 $stubborn 2> /dev/null && ! kill -0 $app 2> /dev/null && took 1 4'

export HOME="$tmp/home"
mkdir -p "$HOME/Library/Logs/DiagnosticReports"
touch "$tmp/since"
sleep 1
echo 'flutter: rdf-pods done' >"$tmp/console"
began=$SECONDS
check "no wait for a crash report after the line" eval 'wait_for_crash_report rdf-pods "$tmp/console" "$tmp/stream" "$tmp/since" && took 0 0'
: >"$tmp/console"
later 1 report "$HOME/Library/Logs/DiagnosticReports/Runner.ips"
began=$SECONDS
check "without the line, a crash report ends the wait" eval 'wait_for_crash_report rdf-pods "$tmp/console" "$tmp/stream" "$tmp/since" && took 1 3'
rm "$HOME/Library/Logs/DiagnosticReports/Runner.ips"
began=$SECONDS
check "without a report, at most LAUNCH_CRASH_WAIT" eval 'LAUNCH_CRASH_WAIT=1 wait_for_crash_report rdf-pods "$tmp/console" "$tmp/stream" "$tmp/since"; took 1 3'

# The launch steps: they load the waits and sleep no fixed time.
workflow="$root/.github/workflows/flutter-full.yaml"
check "both shared function files load the waits" \
  [ "$(grep -c '^          \. "\$GITHUB_WORKSPACE/.github/scripts/launch_wait.sh"$' "$workflow")" = 2 ]
launches="$(awk '/^          launch\(\) \($/ {on = 1} on {print} on && /^          \)$/ {on = 0}' "$workflow")"
check "two launch functions" [ "$(grep -c 'wait_for_app ' <<<"$launches")" = 2 ]
check "no fixed sleep in them" eval '! grep -nE "^\s*sleep [0-9]" <<<"$launches"'

echo "launch_wait_test: $passed passed, $failed failed"
[ "$failed" = 0 ]
