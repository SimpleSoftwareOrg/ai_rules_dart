#!/usr/bin/env bash
# Tests last_rc_issue.sh against a fake gh. Offline, seconds.
set -o errexit -o nounset -o pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
set -o errexit -o nounset -o pipefail
w="$FAKE_DIR"
echo "$*" >>"$w/calls"
prev=""
for arg in "$@"; do
  if [ "$prev" = --body-file ]; then
    cat "$arg" >>"$w/bodies"
    echo "----" >>"$w/bodies"
  fi
  if [ "$prev" = --jq ]; then
    jq_filter="$arg"
  fi
  prev="$arg"
done
case "$1 $2" in
  "issue list")
    jq -r "$jq_filter" "$w/open"
    ;;
  "api "*)
    path="$(tr ' ' '\n' <<<"$*" | grep -m1 '^repos/')"
    path="${path%%\?*}"
    case "$path" in
      */jobs) f=jobs ;;
      */branches/main) f=branch ;;
      */compare/*) f=compare ;;
      *) f=run ;;
    esac
    jq -r "$jq_filter" "$w/$f"
    ;;
  "label create" | "issue comment" | "issue create" | "issue close") ;;
  *) echo "fake gh: unexpected: $*" >&2; exit 2 ;;
esac
FAKE
chmod +x "$work/bin/gh"

PASS=0
FAILS=0
ok() { PASS=$((PASS + 1)); }
bad() { echo "FAIL $*"; FAILS=$((FAILS + 1)); }
check() { local name="$1"; shift; if "$@"; then ok; else bad "$name"; fi; }

sha="1111111111111111111111111111111111111111"
main_sha="2222222222222222222222222222222222222222"

run_case() {
  local open_json="$1" jobs_json="$2" status="${3:-ahead}" run_conclusion="${4:-success}"
  rm -rf "$work/calls" "$work/bodies"
  touch "$work/calls" "$work/bodies"
  echo "$open_json" >"$work/open"
  if [[ "$jobs_json" == \{* ]]; then
    printf '%s\n' "$jobs_json" >"$work/jobs"
  else
    echo "{\"jobs\": $jobs_json}" >"$work/jobs"
  fi
  echo "{\"head_sha\": \"$sha\", \"conclusion\": \"$run_conclusion\"}" >"$work/run"
  echo "{\"commit\": {\"sha\": \"$main_sha\"}}" >"$work/branch"
  echo "{\"status\": \"$status\"}" >"$work/compare"
  PATH="$work/bin:$PATH" FAKE_DIR="$work" REPO=o/r RUN_URL=https://x/runs/99 WORKFLOW="Flutter CI" \
    bash "$here/last_rc_issue.sh" --run 99 >"$work/out" 2>&1 || echo "exit $?" >>"$work/out"
}
calls() { grep -c -- "$1" "$work/calls" || true; }

red_job='{"name": "Bazel last_rc (early warning)", "conclusion": "failure", "html_url": "https://x/jobs/1"}'
red_win='{"name": "Bazel last_rc (windows_example, windows-latest)", "conclusion": "timed_out", "html_url": "https://x/jobs/2"}'
green_job='{"name": "Bazel last_rc (early warning)", "conclusion": "success", "html_url": "https://x/jobs/3"}'
skip_job='{"name": "Bazel last_rc (early warning)", "conclusion": "skipped", "html_url": "https://x/jobs/4"}'
other_fail='{"name": "Unit tests (part 1)", "conclusion": "failure", "html_url": "https://x/jobs/5"}'

mine='{"number": 42, "title": "Bazel last_rc failed (Flutter CI)", "author": {"login": "app/github-actions"}}'
theirs='{"number": 43, "title": "Bazel last_rc failed (Flutter CI)", "author": {"login": "someone"}}'

# 1. Red run with no open issue -> creates one issue with label last_rc.
run_case "[]" "[$red_job, $red_win, $other_fail]"
check "red opens one issue" test "$(calls "issue create")" -eq 1
check "uses last_rc label" grep -Fq -- "--label last_rc" "$work/calls"
check "names both failed last_rc jobs" grep -Fq -- "Bazel last_rc (windows_example, windows-latest)" "$work/bodies"
check "ignores non-last_rc failures" bash -c '! grep -Fq "Unit tests (part 1)" "'"$work/bodies"'"'

# 2. Red run with open issue by app/github-actions -> comments, does not create.
run_case "[$theirs, $mine]" "[$red_job]"
check "red comments on existing issue" test "$(calls "issue comment 42 ")" -eq 1
check "red does not create duplicate" test "$(calls "issue create")" -eq 0

# 3. Red run with open issue only by a human -> creates app issue.
run_case "[$theirs]" "[$red_job]"
check "ignores human-authored issue" test "$(calls "issue create")" -eq 1

# 4. Green run with open issue -> closes it.
run_case "[$mine]" "[$green_job]"
check "green closes open issue" test "$(calls "issue close 42 ")" -eq 1
check "green does not open issue" test "$(calls "issue create")" -eq 0

# 5. Green run with no open issue -> no issue write calls.
run_case "[]" "[$green_job]"
check "green without open issue does nothing" test "$(calls "issue create")$(calls "issue comment")$(calls "issue close")" = "000"

# 6. All last_rc jobs skipped -> leaves open issue open.
run_case "[$mine]" "[$skip_job]"
check "all-skipped does not close open issue" test "$(calls "issue close")" -eq 0
check "all-skipped does not comment or create" test "$(calls "issue create")$(calls "issue comment")" = "00"

# 7. Non-main commit or cancelled run -> ignored.
run_case "[]" "[$red_job]" "diverged" "success"
check "non-main commit ignored" test "$(calls "issue create")" -eq 0
run_case "[]" "[$red_job]" "ahead" "cancelled"
check "cancelled run ignored" test "$(calls "issue create")" -eq 0

# 8. Multi-page /jobs response (> 100 jobs across 2 pages) slurps into one array.
pad_jobs="$(jq -cn --argjson j "$other_fail" '[range(100) | $j | .name = "Unit tests (part \(.))"]')"
page1="$(printf '{"jobs": %s}' "$(jq -cn --argjson p "$pad_jobs" --argjson r "$red_job" '$p + [$r]')")"
page2="$(printf '{"jobs": [%s]}' "$red_win")"
run_case "[]" "$page1"$'\n'"$page2"
check "multi-page opens one issue" test "$(calls "issue create")" -eq 1
check "multi-page counts both failed jobs" grep -Fq -- "(2 failed)" "$work/out"
check "multi-page reports page 1 and page 2 jobs" bash -c 'grep -Fq "https://x/jobs/1" "'"$work/bodies"'" && grep -Fq "https://x/jobs/2" "'"$work/bodies"'"'

# 9. The jobs with strict flags have an issue of their own, in both workflows, and leave that of last_rc alone.
red_strict='{"name": "Bazel strict flags (burn-in)", "conclusion": "failure", "html_url": "https://x/jobs/6"}'
red_dart='{"name": "strict (part 2)", "conclusion": "timed_out", "html_url": "https://x/jobs/7"}'
green_strict='{"name": "strict (part 1)", "conclusion": "success", "html_url": "https://x/jobs/8"}'
quick='{"name": "quick-b (hermetic-strict)", "conclusion": "failure", "html_url": "https://x/jobs/9"}'
strict_mine='{"number": 44, "title": "Bazel strict flags failed (Flutter CI)", "author": {"login": "app/github-actions"}}'
run_case "[$mine]" "[$red_strict, $red_dart, $green_strict, $quick, $skip_job]"
check "red strict opens one issue" test "$(calls "issue create .*--title Bazel strict flags failed (Flutter CI) --label strict-flags")" -eq 1
check "red strict names both jobs and no other" test "$(grep -c "https://x/jobs/" "$work/bodies")" -eq 2
check "red strict leaves the issue of last_rc" test "$(calls "issue comment")$(calls "issue close")" = "00"
run_case "[$mine, $strict_mine]" "[$green_job, $red_strict]"
check "one red, one green: each its own issue" test "$(calls "issue close 42 ")$(calls "issue comment 44 ")$(calls "issue create")" = "110"
run_case "[$strict_mine]" "[$green_strict]"
check "green strict closes its issue" test "$(calls "issue close 44 ")" -eq 1

echo "last_rc_issue_test: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
