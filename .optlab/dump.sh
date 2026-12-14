#!/usr/bin/env bash
# Bazel makes a finished test's test.xml read-only, so the replay writes its own.
# --run_under: writes replay.sh beside itself, which repeats this exact test command, then runs the test.
d="$(cd "$(dirname "$0")" && pwd)"
{ export -p; echo "cd '$PWD'"; echo "mkdir -p '$d/tmp'; export TEST_TMPDIR='$d/tmp' XML_OUTPUT_FILE='$d/test.xml'"; printf 'exec'; printf ' %q' "$@"; echo; } > "$d/replay.sh"
exec "$@"
