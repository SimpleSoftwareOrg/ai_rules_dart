#!/usr/bin/env bash
# --run_under: writes replay.sh beside itself, which repeats this exact test command, then runs the test.
d="$(cd "$(dirname "$0")" && pwd)"
{ export -p; echo "cd '$PWD'"; echo 'mkdir -p "$TEST_TMPDIR"'; printf 'exec'; printf ' %q' "$@"; echo; } > "$d/replay.sh"
exec "$@"
