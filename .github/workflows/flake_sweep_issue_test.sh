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
for arg in "$@"; do
  [ "$prev" != --body-file ] || { cat "$arg" >>"$w/bodies"; echo "----" >>"$w/bodies"; }
  prev="$arg"
done
case "$1 $2" in
  "issue list") jq -r "$(sed -n 's/.*--jq //p' <<<"$*")" "$w/open" ;;
  "api --paginate") jq -r "$(sed -n 's/.*--jq //p' <<<"$*")" "$w/artifacts" ;;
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

# --run: the run's sweep artifacts, and nothing else of it.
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
check "--run, a green sweep: only the list" test "$(calls .)" -eq 1
RUN='1;x' report '[]'
check "--run: not a run id" test "$(calls .)" -eq 0

echo "flake_sweep_issue_test: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
