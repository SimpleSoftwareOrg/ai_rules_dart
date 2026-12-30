#!/usr/bin/env bash
# Pins an app again with real Gradle, in the app's folder, and fails when the pin differs from the one that is
# checked in. (Not `-- --check`, which wants `flutter pub get` first.) Runs up to three times when a download
# failed, and says at the end whether the network or the pin is at fault.
#
#   android_pin_check.sh bazel run //:android_pin
#
# The status is the last attempt's. PIN_CHECK_SLEEP is for tests.
set -euo pipefail
[ "$#" -ge 1 ] || { echo "android_pin_check.sh: usage: android_pin_check.sh <command> [args...]" >&2; exit 2; }
# What Java, Gradle, its wrapper and Bazel print for a download that failed for no fault of the project. Of a
# Gradle plugin it could not download Gradle says no cause, only that it could not resolve it.
network='(connect|connection|read) timed out|connection (refused|reset)|handshake|Remote host terminated|UnknownHostException|SocketTimeoutException|No such host|Name or service not known|Temporary failure in name resolution|Network is unreachable|Premature end of|status code (408|429|5[0-9][0-9])|GET returned (408|429|5[0-9][0-9])|Downloading from .* failed|could not resolve plugin artifact'
log="$(mktemp)"
trap 'rm -f "$log"' EXIT
for attempt in 1 2 3; do
    rc=0
    "$@" 2>&1 | tee "$log" || rc=$?
    if [ "$rc" -eq 0 ]; then
        git diff --exit-code -- android_model.json || { echo "::error::wrong pin: Gradle writes another android_model.json than the one that is checked in"; exit 1; }
        exit 0
    fi
    hit="$(grep -aiEo "$network" "$log" | head -1 || true)"
    [ -n "$hit" ] || exit "$rc"
    [ "$attempt" -eq 3 ] || { echo "::warning::a download failed ('$hit'): running again, attempt $((attempt + 1)) of 3"; sleep "${PIN_CHECK_SLEEP:-20}"; }
done
echo "::error::network error, not a wrong pin: a download failed three times ('$hit'); run the job again"
exit "$rc"
