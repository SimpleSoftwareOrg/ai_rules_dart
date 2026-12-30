#!/usr/bin/env bash
# Runs a command again when it failed on a network blip while Bazel fetched a repository (CI-WIN1).
#
# Source this file, then:  retry_on_fetch_failure <log> <command> [args...]
#
# The command's output is appended to <log>. The command runs once more, up to RETRY_FETCH_ATTEMPTS attempts in all
# (default 2) after RETRY_FETCH_SLEEP seconds (default 20), only when ALL of this holds for the failed attempt's output:
#
#   1. a line names a repository or CocoaPods CDN fetch: `An error occurred during the fetch of repository`,
#      `fetch_repo:` (gazelle's Go module fetch), `Error downloading [` (Bazel's downloader),
#      `Error accessing registry`, a CocoaPods CDN/downloader line (`CDN: trunk`, `cdn.cocoapods.org`,
#      `cdn_source.rb`, `Pod::Downloader`), `curl: (<n>)`, `fatal: unable to access `,
#      or the Windows sharing violation `no such package '...': ...<uuid>.recorded_inputs (The process cannot access
#      the file because it is being used by another process)`: two Bazel servers of one shard share the repository
#      contents cache and one read the other's record while it was written; the next attempt finds the repository; and
#   2. a line of that kind ends in a network error: a TLS, read or connect timeout, a reset or refused connection, a
#      name that does not resolve, an HTTP 5xx (or CocoaPods CDN 408/429/5xx/timeout/SSL error); and
#   3. no test failed: no test result line `//x:y ... FAILED|TIMEOUT|FLAKY`, and no `Executed N out of M tests` line that
#      counts a failure. Tests that passed, or that Bazel left out because of the fetch, do not stop the second attempt
#      (it takes the passed ones from the cache).
#
# A test that times out, refuses a connection or prints "dial tcp" is never run again: its output has a failed test,
# and its lines are not fetch lines. A failure of the build for another reason, an HTTP 404 and a real test failure are
# returned at once. Bazel keeps every repository it fetched, so the next attempt fetches only what is missing. The
# status is the last attempt's.
RETRY_FETCH_CONTEXT='An error occurred during the fetch of repository|fetch_repo:|Error downloading \[|Error accessing registry|no such package .*\.recorded_inputs|ERROR: .*\.recorded_inputs|CDN: trunk|cdn\.cocoapods\.org|cdn_source\.rb|Pod::Downloader|curl: \([0-9]+\)|fatal: unable to access '
RETRY_FETCH_NETWORK='TLS handshake timeout|[Cc]onnection reset|[Cc]onnection refused|i/o timeout|[Rr]ead timed out|[Cc]onnect timed out|timed out after|unexpected EOF|Could not resolve host|Unknown host|no such host|dial tcp|GET returned 5[0-9][0-9]|HTTP/[0-9.]+ 5[0-9][0-9]|Bad Gateway|Service Unavailable|Gateway Time-?out|Network is unreachable|\.recorded_inputs \(The process cannot access the file because it is being used by another process\)|Timeout was reached|Couldn'\''t connect to server|Response: (0|408|429|5[0-9][0-9])|Net::(Open|Read)Timeout|OpenURI::HTTPError: 5[0-9][0-9]|OpenSSL::SSL::SSLError|Errno::E(CONNRESET|CONNREFUSED|TIMEDOUT|HOSTUNREACH)|SocketError|Timeout::Error|SSL connect error|Failed to connect to|Connection timed out|The requested URL returned error: 5[0-9][0-9]'
RETRY_FETCH_TESTS='^Executed [0-9]+ out of [0-9]+ tests?:.* fail|^//[^ ]+ .*(FAILED|TIMEOUT|FLAKY)'

# The reason to run again, from the attempt's output on stdin: the network error of a fetch line, or nothing.
fetch_network_error() {
    local out
    out="$(sed 's/\x1b\[[0-9;]*m//g')"
    if printf '%s\n' "$out" | grep -aEq "$RETRY_FETCH_TESTS"; then return 0; fi
    printf '%s\n' "$out" | grep -aE "$RETRY_FETCH_CONTEXT" | grep -aEo "$RETRY_FETCH_NETWORK" | head -1 || true
}

retry_on_fetch_failure() {
    local log="$1" attempts="${RETRY_FETCH_ATTEMPTS:-2}" n=1 rc start hit
    shift
    # A non-numeric value makes `[ "$n" -ge "$attempts" ]` an error that reads as false: the loop would never end.
    if ! [[ "$attempts" =~ ^[1-9][0-9]*$ ]]; then
        echo "ci_retry_on_fetch_failure.sh: RETRY_FETCH_ATTEMPTS must be a positive integer, got '$attempts'" >&2
        exit 2
    fi
    while :; do
        start="$(wc -c <"$log" 2>/dev/null || echo 0)"
        start="${start//[[:space:]]/}"
        rc=0
        # RETRY_FETCH_ACTIVE: retry_bin/bazel leaves the second attempt to this function.
        RETRY_FETCH_ACTIVE=1 "$@" >>"$log" 2>&1 || rc=$?
        [ "$rc" -eq 0 ] && return 0
        [ "$n" -ge "$attempts" ] && return "$rc"
        hit="$(tail -c +"$((start + 1))" "$log" | fetch_network_error)"
        [ -n "$hit" ] || return "$rc"
        n=$((n + 1))
        echo "::warning::fetch failed on a network error ('$hit'): running again, attempt $n of $attempts" | tee -a "$log"
        sleep "${RETRY_FETCH_SLEEP:-20}"
    done
}
