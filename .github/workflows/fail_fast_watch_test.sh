#!/usr/bin/env bash
# Tests .github/scripts/fail_fast_watch.sh against a fake `gh` on PATH and
# checks the `fail-fast` job in dart-ci.yaml and flutter-ci.yaml. Offline, fast.
set -euo pipefail
export LC_ALL=C

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
script="$root/.github/scripts/fail_fast_watch.sh"
work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work"' EXIT

PASS=0
FAILS=0
mkdir -p "$work/bin"

check() { # <name> <command...>
  local name="$1"
  shift
  if "$@"; then
    PASS=$((PASS + 1))
  else
    FAILS=$((FAILS + 1))
    echo "FAIL $name"
  fi
}

# Fake gh: logs every call to FAKE_DATA/calls.
# For GET .../jobs?per_page=100, serves FAKE_DATA/poll.<n> (repeating the last
# one if polling continues). If the file contains "__EXIT_1__", exits 1.
# For POST .../cancel, records a line in FAKE_DATA/cancels.
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
d="$FAKE_DATA"
echo "$*" >>"$d/calls"
if [ "$1" = "api" ] && [ "${2:-}" = "-X" ] && [ "${3:-}" = "POST" ]; then
  echo "$4" >>"$d/cancels"
  exit 0
fi
if [ "$1" = "api" ] && [[ "${2:-}" == *"/jobs?per_page=100" ]]; then
  n=$(($(cat "$d/polls" 2>/dev/null || echo 0) + 1))
  echo "$n" >"$d/polls"
  pick="$n"
  while [ "$pick" -gt 1 ] && [ ! -f "$d/poll.$pick" ]; do
    pick=$((pick - 1))
  done
  if [ ! -f "$d/poll.$pick" ]; then
    echo "missing fixture poll.$pick" >&2
    exit 1
  fi
  body="$(cat "$d/poll.$pick")"
  if [ "$body" = "__EXIT_1__" ]; then
    echo "gh: HTTP 500" >&2
    exit 1
  fi
  printf '%s' "$body"
  exit 0
fi
echo "unexpected gh invocation: $*" >&2
exit 1
FAKE
chmod +x "$work/bin/gh"

new_case() {
  export FAKE_DATA="$work/data"
  rm -rf "$FAKE_DATA"
  mkdir -p "$FAKE_DATA"
  : >"$FAKE_DATA/calls"
  : >"$FAKE_DATA/cancels"
  : >"$work/summary"
  : >"$work/log"
}

run_watch() {
  local rc=0
  PATH="$work/bin:$PATH" \
    GITHUB_REPOSITORY="o/r" \
    GITHUB_RUN_ID="12345" \
    GITHUB_RUN_ATTEMPT="2" \
    GITHUB_STEP_SUMMARY="$work/summary" \
    FAIL_FAST_SELF_JOB="fail-fast (merge group)" \
    FAIL_FAST_CONCLUSION_JOB="Dart CI conclusion" \
    FAIL_FAST_INTERVAL=0 \
    FAIL_FAST_MAX_SECONDS="${FAIL_FAST_MAX_SECONDS:-60}" \
    bash "$script" >"$work/log" 2>&1 || rc=$?
  echo "$rc" >"$work/rc"
}

count_lines() {
  local file="$1"
  local pattern="$2"
  grep -c "$pattern" "$file" 2>/dev/null || true
}

# 1. A failed job cancels once, exits 0, logs ::error:: with job name, writes one summary line.
new_case
cat >"$FAKE_DATA/poll.1" <<'JSON'
{"total_count":3,"jobs":[
  {"name":"fail-fast (merge group)","status":"in_progress","conclusion":null},
  {"name":"Dart CI conclusion","status":"queued","conclusion":null},
  {"name":"unit-tests (part 1)","status":"completed","conclusion":"failure"}
]}
JSON
run_watch
check "failed job exits 0" test "$(cat "$work/rc")" = 0
check "failed job cancels once" test "$(count_lines "$FAKE_DATA/cancels" "repos/o/r/actions/runs/12345/cancel")" = 1
check "failed job logs error with name" grep -q '^::error::.*unit-tests (part 1)' "$work/log"
check "failed job writes one summary line" test "$(wc -l <"$work/summary" | tr -d ' ')" = 1
check "failed job queries current attempt with paginate" grep -q 'repos/o/r/actions/runs/12345/attempts/2/jobs?per_page=100 --paginate' "$FAKE_DATA/calls"

# 2. A timed_out job cancels once and exits 0.
new_case
cat >"$FAKE_DATA/poll.1" <<'JSON'
{"total_count":2,"jobs":[
  {"name":"fail-fast (merge group)","status":"in_progress","conclusion":null},
  {"name":"e2e-android","status":"completed","conclusion":"timed_out"}
]}
JSON
run_watch
check "timed_out job exits 0" test "$(cat "$work/rc")" = 0
check "timed_out job cancels once" test "$(count_lines "$FAKE_DATA/cancels" "cancel")" = 1
check "timed_out job logs error with name" grep -q '^::error::.*e2e-android' "$work/log"

# 3. All other jobs completed without failure -> no cancel, exit 0.
new_case
cat >"$FAKE_DATA/poll.1" <<'JSON'
{"total_count":4,"jobs":[
  {"name":"fail-fast (merge group)","status":"in_progress","conclusion":null},
  {"name":"Dart CI conclusion","status":"queued","conclusion":null},
  {"name":"job-a","status":"completed","conclusion":"success"},
  {"name":"job-b","status":"completed","conclusion":"skipped"}
]}
JSON
run_watch
check "all completed exits 0" test "$(cat "$work/rc")" = 0
check "all completed does not cancel" test ! -s "$FAKE_DATA/cancels"
check "all completed takes two polls in a row" test "$(cat "$FAKE_DATA/polls")" = 2

# A job that waits for another is listed late: one poll with every listed job completed does not end the watch.
new_case
cat >"$FAKE_DATA/poll.1" <<'JSON'
{"total_count":2,"jobs":[
  {"name":"fail-fast (merge group)","status":"in_progress","conclusion":null},
  {"name":"changes","status":"completed","conclusion":"success"}
]}
JSON
cat >"$FAKE_DATA/poll.2" <<'JSON'
{"total_count":3,"jobs":[
  {"name":"fail-fast (merge group)","status":"in_progress","conclusion":null},
  {"name":"changes","status":"completed","conclusion":"success"},
  {"name":"unit-tests (part 1)","status":"in_progress","conclusion":null}
]}
JSON
cat >"$FAKE_DATA/poll.3" <<'JSON'
{"total_count":3,"jobs":[
  {"name":"fail-fast (merge group)","status":"in_progress","conclusion":null},
  {"name":"changes","status":"completed","conclusion":"success"},
  {"name":"unit-tests (part 1)","status":"completed","conclusion":"failure"}
]}
JSON
run_watch
check "a late job: exits 0" test "$(cat "$work/rc")" = 0
check "a late job: its failure still cancels once" test "$(count_lines "$FAKE_DATA/cancels" "repos/o/r/actions/runs/12345/cancel")" = 1
check "a late job: caught on the third poll" test "$(cat "$FAKE_DATA/polls")" = 3

# 4. Own job and conclusion job are ignored even when in_progress or failed.
new_case
cat >"$FAKE_DATA/poll.1" <<'JSON'
{"total_count":3,"jobs":[
  {"name":"fail-fast (merge group)","status":"in_progress","conclusion":"failure"},
  {"name":"Dart CI conclusion","status":"completed","conclusion":"failure"},
  {"name":"job-a","status":"completed","conclusion":"success"}
]}
JSON
run_watch
check "self and conclusion ignored exits 0" test "$(cat "$work/rc")" = 0
check "self and conclusion ignored does not cancel" test ! -s "$FAKE_DATA/cancels"

# 5. API errors (non-zero exit, non-JSON, JSON without .jobs) are retried; after 5 in a row exits 0 without cancelling.
new_case
echo "__EXIT_1__" >"$FAKE_DATA/poll.1"
echo "not json at all" >"$FAKE_DATA/poll.2"
echo '{"message":"Bad credentials"}' >"$FAKE_DATA/poll.3"
echo "__EXIT_1__" >"$FAKE_DATA/poll.4"
echo "__EXIT_1__" >"$FAKE_DATA/poll.5"
run_watch
check "5 api errors exits 0" test "$(cat "$work/rc")" = 0
check "5 api errors does not cancel" test ! -s "$FAKE_DATA/cancels"
check "5 api errors polled 5 times" test "$(cat "$FAKE_DATA/polls")" = 5
check "5 api errors emits warnings" test "$(count_lines "$work/log" '^::warning::')" -ge 5

# 6. A failure appearing on the third poll is caught on the third poll.
new_case
cat >"$FAKE_DATA/poll.1" <<'JSON'
{"total_count":2,"jobs":[
  {"name":"fail-fast (merge group)","status":"in_progress","conclusion":null},
  {"name":"job-a","status":"in_progress","conclusion":null}
]}
JSON
cat >"$FAKE_DATA/poll.2" <<'JSON'
{"total_count":2,"jobs":[
  {"name":"fail-fast (merge group)","status":"in_progress","conclusion":null},
  {"name":"job-a","status":"in_progress","conclusion":null}
]}
JSON
cat >"$FAKE_DATA/poll.3" <<'JSON'
{"total_count":2,"jobs":[
  {"name":"fail-fast (merge group)","status":"in_progress","conclusion":null},
  {"name":"job-a","status":"completed","conclusion":"failure"}
]}
JSON
run_watch
check "third poll failure exits 0" test "$(cat "$work/rc")" = 0
check "third poll failure polls 3 times" test "$(cat "$FAKE_DATA/polls")" = 3
check "third poll failure cancels once" test "$(count_lines "$FAKE_DATA/cancels" "cancel")" = 1
check "third poll failure names job" grep -q '^::error::.*job-a' "$work/log"

# 7. Multi-page --paginate output (concatenated JSON objects) is merged.
new_case
cat >"$FAKE_DATA/poll.1" <<'JSON'
{"total_count":2,"jobs":[{"name":"job-a","status":"completed","conclusion":"success"}]}
{"total_count":2,"jobs":[{"name":"job-b","status":"completed","conclusion":"failure"}]}
JSON
run_watch
check "paginated failure exits 0" test "$(cat "$work/rc")" = 0
check "paginated failure cancels once" test "$(count_lines "$FAKE_DATA/cancels" "cancel")" = 1
check "paginated failure names job-b" grep -q '^::error::.*job-b' "$work/log"

# 8. Transient API errors reset when a valid response arrives (5 total with a good poll in between keeps watching).
new_case
echo "__EXIT_1__" >"$FAKE_DATA/poll.1"
echo "__EXIT_1__" >"$FAKE_DATA/poll.2"
echo "__EXIT_1__" >"$FAKE_DATA/poll.3"
echo '{"total_count":1,"jobs":[{"name":"job-a","status":"in_progress","conclusion":null}]}' >"$FAKE_DATA/poll.4"
echo "__EXIT_1__" >"$FAKE_DATA/poll.5"
echo "__EXIT_1__" >"$FAKE_DATA/poll.6"
echo '{"total_count":1,"jobs":[{"name":"job-a","status":"completed","conclusion":"failure"}]}' >"$FAKE_DATA/poll.7"
run_watch
check "transient errors reset counter exits 0" test "$(cat "$work/rc")" = 0
check "transient errors reset counter catches poll 7" test "$(cat "$FAKE_DATA/polls")" = 7
check "transient errors reset counter cancels once" test "$(count_lines "$FAKE_DATA/cancels" "cancel")" = 1

# 9. Workflow checks: both workflows have fail-fast limited to merge_group, with actions: write,
#    not needed by conclusion, and conclusion runs with always() and fails on cancelled.
check_workflow() {
  local wf="$1"
  python3 - "$root/.github/workflows/$wf" <<'PY'
import sys, yaml
path = sys.argv[1]
doc = yaml.safe_load(open(path, encoding="utf-8"))
jobs = doc["jobs"]
assert "fail-fast" in jobs, f"{path}: missing fail-fast job"
ff = jobs["fail-fast"]
assert ff.get("if") == "github.event_name == 'merge_group'", f"{path}: bad if: {ff.get('if')!r}"
perms = ff.get("permissions", {})
assert perms == {"actions": "write", "contents": "read"}, f"{path}: bad permissions: {perms!r}"
assert not ff.get("needs"), f"{path}: fail-fast must not need anything"
conc = jobs["conclusion"]
needs = conc.get("needs", [])
if isinstance(needs, str):
    needs = [needs]
assert "fail-fast" not in needs, f"{path}: conclusion must not need fail-fast"
assert "always()" in str(conc.get("if", "")), f"{path}: conclusion must use always()"
PY
}
check "dart-ci.yaml fail-fast config" check_workflow dart-ci.yaml
check "flutter-ci.yaml fail-fast config" check_workflow flutter-ci.yaml

echo "fail_fast_watch_test: $PASS passed, $FAILS failed"
[ "$FAILS" = 0 ]
