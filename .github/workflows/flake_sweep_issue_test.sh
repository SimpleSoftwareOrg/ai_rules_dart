#!/usr/bin/env bash
# Tests flake_sweep_issue.sh against a fake gh. Offline, seconds.
set -o errexit -o nounset -o pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
# The fake gh serves the open issues from $work/open and records every call in $work/calls, a body under its flag.
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
w="$FAKE_DIR"
echo "$*" >>"$w/calls"
prev=""
program=""
for arg in "$@"; do
  [ "$prev" != --body-file ] || { cat "$arg" >>"$w/bodies"; echo "----" >>"$w/bodies"; }
  [ "$prev" != --jq ] || program="$arg"
  prev="$arg"
done
case "$1 $2" in
  "issue list") jq -r "$program" "$w/open" ;;
  "api "*)
    # The fixture by the path: <run>/artifacts, <run>/jobs, <run>, branches/main, compare/<base>...<head>.
    path="$(tr ' ' '\n' <<<"$*" | grep -m1 '^repos/')"
    path="${path%%\?*}"
    case "$path" in
      */artifacts) f=artifacts ;;
      */jobs) f=jobs ;;
      */branches/main) f=branch ;;
      */compare/*) f=compare ;;
      *) f=run ;;
    esac
    jq -r "$program" "$w/$f"
    ;;
  "run download")
    name="$(sed -n 's/.* --name \([^ ]*\) .*/\1/p' <<<"$*")"
    to="$(sed -n 's/.* --dir \([^ ]*\)$/\1/p' <<<"$*")"
    mkdir -p "$to"
    cp "$w/artifact.$name" "$to/problems.json"
    ;;
  "label create" | "issue comment" | "issue create") ;;
  *) echo "fake gh: unexpected: $*" >&2; exit 2 ;;
esac
FAKE
chmod +x "$work/bin/gh"

PASS=0
FAILS=0
ok() { PASS=$((PASS + 1)); }
bad() { echo "FAIL $*"; FAILS=$((FAILS + 1)); }
check() { local name="$1"; shift; if "$@"; then ok; else bad "$name"; fi; }
# report <open issues JSON> <problems JSON>...: runs the script on one problems.json per argument
report() {
  rm -rf "$work/in" "$work/calls" "$work/bodies"
  mkdir -p "$work/in"
  echo "$1" >"$work/open"
  shift
  local k=0 p
  for p in "$@"; do
    k=$((k + 1))
    mkdir -p "$work/in/part-$k"
    echo "$p" >"$work/in/part-$k/problems.json"
  done
  touch "$work/calls" "$work/bodies"
  PATH="$work/bin:$PATH" FAKE_DIR="$work" REPO=o/r RUN_URL=https://x/runs/7 SWEEP="Dart Full matrix" \
    bash "$here/flake_sweep_issue.sh" ${RUN:+--run "$RUN"} "$work/in" >"$work/out" 2>&1 || echo "exit $?" >>"$work/out"
}
calls() { grep -c -- "$1" "$work/calls" || true; }
mine='{"number": 4, "title": "Flake sweep: //a:t", "author": {"login": "app/github-actions"}}'
theirs='{"number": 5, "title": "Flake sweep: //b:u", "author": {"login": "someone"}}'
t='{"label": "//a:t", "rules": ["FLAKY"], "run": "run 2, shard 1, attempt 1", "log": "Expected: 1\n@owner see ``` #12"}'
u='{"label": "//b:u", "rules": ["shard 1: p95 40.0s is over half of its 60s timeout"], "run": "run 3, shard 1, attempt 1", "log": "slow"}'

report '[]'
check "nothing found: no call" test "$(calls .)" -eq 0
report '[]' '[]'
check "an empty report: no call" test "$(calls .)" -eq 0

report "[$theirs]" "[$t]" "[$u]"
check "a new label: an issue" test "$(calls "issue create")" -eq 2
check "the title is the label" grep -Fq -- "--title Flake sweep: //a:t --label flake-sweep" "$work/calls"
check "somebody else's issue of that title does not count" grep -Fq -- "--title Flake sweep: //b:u" "$work/calls"
check "the rule" grep -Fq -- '- `FLAKY`' "$work/bodies"
check "which run" grep -Fq -- "The end of the log of run 2, shard 1, attempt 1:" "$work/bodies"
check "the run" grep -Fq -- "The flake sweep of Dart Full matrix was red for \`//a:t\` in https://x/runs/7" "$work/bodies"
check "the log in a fence" grep -Fxq -- "@owner see ''' #12" "$work/bodies"
check "no fence closes early" test "$(grep -c '^````' "$work/bodies")" -eq 4
check "never blocks, says so" grep -Fq -- "never block a merge or a release" "$work/bodies"

report "[$mine, $theirs]" "[$t]" "[$t, $u]"
check "an open issue of the label: a comment, no second issue" test "$(calls "issue comment 4 ")" -eq 1
check "one issue per label, however often the run names it" test "$(calls "issue create")" -eq 1
check "the comment has the run" grep -Fq -- "https://x/runs/7" "$work/bodies"

report '[]' '[{"label": "//a:t`\n@x", "rules": ["FLAKY"], "run": "", "log": ""}]'
check "not a label: skipped" test "$(calls "issue create")" -eq 0
check "not a label: said" grep -Fq "not a test label, skipped" "$work/out"
report '[]' '[{"label": "@@rules_x+//p/q:t_test", "rules": ["failed: TIMEOUT"], "run": "run 1, shard 2, attempt 1", "log": "x"}]'
check "an external label is one" test "$(calls "issue create")" -eq 1
report '[]' '[{"label": "//a:bad_analysis", "rules": ["failed: ANALYSIS_FAILURE"], "run": "analysis", "log": "Error in fail: boom"}]'
check "an analysis failure opens an issue for the target" grep -Fq -- "--title Flake sweep: //a:bad_analysis --label flake-sweep" "$work/calls"
check "an analysis failure records its rule" grep -Fq -- '- `failed: ANALYSIS_FAILURE`' "$work/bodies"
check "an analysis failure records its place" grep -Fq -- "The end of the log of analysis:" "$work/bodies"
check "an analysis failure records its traceback" grep -Fxq -- "Error in fail: boom" "$work/bodies"
report '[]' '[{"label": "//flake_sweep:kept_state.json", "rules": ["no build events: kept_state.json is missing"], "run": "the build events", "log": "(no build events written to kept_state.json)"}]'
check "a missing BEP file opens an issue" grep -Fq -- "--title Flake sweep: //flake_sweep:kept_state.json --label flake-sweep" "$work/calls"

# --run: the run's sweep artifacts, and nothing else of it.
echo '{"head_sha": "1111111111111111111111111111111111111111", "conclusion": "success"}' >"$work/run"
echo '{"commit": {"sha": "2222222222222222222222222222222222222222"}}' >"$work/branch"
echo '{"status": "ahead"}' >"$work/compare"
echo '{"jobs": []}' >"$work/jobs"
echo '{"artifacts": [{"name": "flake-sweep-push-report-part-2", "expired": false}, {"name": "flake-sweep-nightly-report", "expired": false},
  {"name": "flake-sweep-push-report-part-3", "expired": true}, {"name": "shard-logs-macos-shard-1", "expired": false},
  {"name": "flake-sweep-x-report;rm", "expired": false}]}' >"$work/artifacts"
echo "[$t]" >"$work/artifact.flake-sweep-push-report-part-2"
echo "[$u]" >"$work/artifact.flake-sweep-nightly-report"
RUN=42 report '[]'
check "--run: two artifacts downloaded" test "$(calls "run download 42 ")" -eq 2
check "--run: an issue for each" test "$(calls "issue create")" -eq 2
echo '{"artifacts": []}' >"$work/artifacts"
RUN=42 report '[]'
check "--run, a green sweep: no issue" test "$(calls "issue\|label")" -eq 0
check "--run: the run's commit against the branch main" grep -Fq "compare/1111111111111111111111111111111111111111...2222222222222222222222222222222222222222" "$work/calls"
# A run of a commit that is not on main's history (a tag named `main`) or a cancelled run reports nothing.
echo "[$t]" >"$work/artifact.flake-sweep-nightly-report"
echo '{"artifacts": [{"name": "flake-sweep-nightly-report", "expired": false}]}' >"$work/artifacts"
for status in diverged behind; do
  echo "{\"status\": \"$status\"}" >"$work/compare"
  RUN=42 report '[]'
  check "--run, $status of main: nothing" test "$(calls "download\|issue\|label\|artifacts")" -eq 0
  check "--run, $status of main: said" grep -Fq "not on main's history" "$work/out"
done
echo '{"status": "identical"}' >"$work/compare"
echo '{"head_sha": "1111111111111111111111111111111111111111", "conclusion": "cancelled"}' >"$work/run"
RUN=42 report '[]'
check "--run, a cancelled run: nothing" test "$(calls "download\|issue\|label")" -eq 0
echo '{"head_sha": "1111111111111111111111111111111111111111", "conclusion": "success"}' >"$work/run"
RUN=42 report '[]'
check "--run, main's own commit: reported" test "$(calls "issue create")" -eq 1
# A red sweep job that left no report gets an issue of its own; one that left its report, or no sweep, does not.
echo '{"artifacts": [{"name": "flake-sweep-push-report-part-2", "expired": false}]}' >"$work/artifacts"
echo '{"jobs": [
  {"name": "flake-sweep (part 2)", "conclusion": "failure", "html_url": "https://x/job/2"},
  {"name": "flake-sweep (part 5)", "conclusion": "cancelled", "html_url": "https://x/job/5"},
  {"name": "full / flake-sweep-nightly", "conclusion": "failure", "html_url": "https://x/job/9"},
  {"name": "flake-sweep (part 6)", "conclusion": "success", "html_url": "https://x/job/6"},
  {"name": "Flake sweep (root unit tests, part 2)", "conclusion": "failure", "html_url": "https://x/job/12"},
  {"name": "strict (part 1)", "conclusion": "failure", "html_url": "https://x/job/7"}]}' >"$work/jobs"
nightly='{"number": 8, "title": "Flake sweep: the job full / flake-sweep-nightly left no report", "author": {"login": "app/github-actions"}}'
RUN=42 report "[$nightly]"
check "no report: the test of the report that came" grep -Fq -- "--title Flake sweep: //a:t " "$work/calls"
check "no report: part 5" grep -Fq -- "--title Flake sweep: the job flake-sweep (part 5) left no report" "$work/calls"
check "no report: the nightly comments on its issue" test "$(calls "issue comment 8 ")" -eq 1
check "no report: Flutter CI's sweep" grep -Fq -- "--title Flake sweep: the job Flake sweep (root unit tests, part 2) left no report" "$work/calls"
check "no report: nothing else" test "$(calls "issue create")" -eq 3
check "no report: why and where" grep -Fq -- '- `the job ended cancelled and left no report: a time limit, a build failure, or no build events`' "$work/bodies"
check "no report: the job's log" grep -Fq -- "Its log: https://x/job/5" "$work/bodies"
# The nightly that ran into its time limit: GitHub calls the job and the run cancelled.
echo '{"artifacts": []}' >"$work/artifacts"
echo '{"jobs": [{"name": "flake-sweep-nightly", "conclusion": "cancelled", "html_url": "https://x/job/9"},
  {"name": "coverage", "conclusion": "success", "html_url": "https://x/job/10"}]}' >"$work/jobs"
for event in schedule push workflow_dispatch; do
  echo "{\"head_sha\": \"1111111111111111111111111111111111111111\", \"conclusion\": \"cancelled\", \"event\": \"$event\"}" >"$work/run"
  RUN=42 report '[]'
  [ "$event" = schedule ] && want=1 || want=0
  check "a cancelled run by $event" test "$(calls "issue create .*--title Flake sweep: the job flake-sweep-nightly left no report")" -eq "$want"
done
# Sharded nightly: part 1 leaves its report, part 3 is cut off without one, part 4 passes,
# and a nested `full / flake-sweep-nightly (part 2)` fails without one.
echo "[$t]" >"$work/artifact.flake-sweep-nightly-report-part-1"
echo '{"artifacts": [{"name": "flake-sweep-nightly-report-part-1", "expired": false}]}' >"$work/artifacts"
echo '{"jobs": [
  {"name": "flake-sweep-nightly (part 1)", "conclusion": "failure", "html_url": "https://x/job/11"},
  {"name": "full / flake-sweep-nightly (part 2)", "conclusion": "failure", "html_url": "https://x/job/12"},
  {"name": "flake-sweep-nightly (part 3)", "conclusion": "cancelled", "html_url": "https://x/job/13"},
  {"name": "flake-sweep-nightly (part 4)", "conclusion": "success", "html_url": "https://x/job/14"}]}' >"$work/jobs"
for event in schedule push workflow_dispatch; do
  echo "{\"head_sha\": \"1111111111111111111111111111111111111111\", \"conclusion\": \"cancelled\", \"event\": \"$event\"}" >"$work/run"
  RUN=42 report '[]'
  if [ "$event" = schedule ]; then
    check "nightly shards: part 1 finding reported" grep -Fq -- "--title Flake sweep: //a:t " "$work/calls"
    check "nightly shards: part 1 has no missing-report issue" test "$(calls "flake-sweep-nightly (part 1) left no report")" -eq 0
    check "nightly shards: nested part 2 named" grep -Fq -- "--title Flake sweep: the job full / flake-sweep-nightly (part 2) left no report" "$work/calls"
    check "nightly shards: cancelled part 3 named" grep -Fq -- "--title Flake sweep: the job flake-sweep-nightly (part 3) left no report" "$work/calls"
    check "nightly shards: passing part 4 omitted" test "$(calls "flake-sweep-nightly (part 4)")" -eq 0
    check "nightly shards: exact issue count" test "$(calls "issue create")" -eq 3
  else
    check "nightly shards cancelled by $event: nothing" test "$(calls "issue create")" -eq 0
  fi
done
RUN='1;x' report '[]'
check "--run: not a run id" test "$(calls .)" -eq 0

echo "flake_sweep_issue_test: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
