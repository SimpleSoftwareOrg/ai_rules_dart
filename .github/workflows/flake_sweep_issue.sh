#!/usr/bin/env bash
# Files what a red flake sweep found (flake_sweep_check.py --report) as issues: one open issue per test label, titled
# "Flake sweep: <label>", with the label `flake-sweep`. A label that has one gets a comment, so a test that stays red
# is one issue with a comment per red sweep. Only issues that GitHub Actions opened count, found by their exact title.
# Close an issue when its test is fixed; the next red sweep of that label opens a new one. The sweeps never block a
# release (RELEASING.md, "Where CI runs").
#
#   flake_sweep_issue.sh [--run <id>] <dir>   reads every problems.json under <dir>; none is nothing to do.
#                                             --run first downloads there the run's artifacts flake-sweep-*-report*
#
# Env: REPO (owner/name), GH_TOKEN, RUN_URL, SWEEP (the workflow whose sweep it was, for the text), jq.
set -o errexit -o nounset -o pipefail
: "${REPO:?flake_sweep_issue: REPO is required}" "${RUN_URL:?flake_sweep_issue: RUN_URL is required}"
: "${SWEEP:?flake_sweep_issue: SWEEP is required}"
run=""
if [ "${1:-}" = --run ]; then
  run="${2:?usage: flake_sweep_issue.sh [--run <id>] <dir>}"
  shift 2
fi
dir="${1:?usage: flake_sweep_issue.sh [--run <id>] <dir>}"
label=flake-sweep

if [ -n "$run" ]; then
  [[ "$run" =~ ^[0-9]+$ ]] || { echo "flake_sweep_issue: not a run id: $run" >&2; exit 2; }
  names="$(gh api --paginate "repos/$REPO/actions/runs/$run/artifacts?per_page=100" \
    --jq '.artifacts[] | select(.expired | not) | .name | select(test("^flake-sweep-[a-z]+-report(-part-[0-9]+)?$"))')"
  for name in $names; do
    gh run download "$run" --repo "$REPO" --name "$name" --dir "$dir/$name"
  done
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
find "$dir" -name problems.json -type f -exec cat {} + 2>/dev/null | jq -s 'add // [] | group_by(.label)
  | map({label: .[0].label, rules: ([.[].rules[]] | unique), run: .[0].run, log: .[0].log})' >"$tmp/problems"
if [ "$(jq length "$tmp/problems")" -eq 0 ]; then
  echo "flake_sweep_issue: nothing to report"
  exit 0
fi
gh issue list --repo "$REPO" --label "$label" --state open --limit 500 --json number,title,author \
  --jq '[.[] | select(.author.login == "app/github-actions")]' >"$tmp/open"
gh label create "$label" --repo "$REPO" --force --color FBCA04 \
  --description "A test that the flake sweep found flaky, failing or too slow" >/dev/null

n="$(jq length "$tmp/problems")"
i=0
while [ "$i" -lt "$n" ]; do
  jq ".[$i]" "$tmp/problems" >"$tmp/one"
  i=$((i + 1))
  test_label="$(jq -r .label "$tmp/one")"
  # A Bazel label, nothing else, goes into a title.
  if ! grep -Eqx '@{0,2}[A-Za-z0-9_.+~-]*//[A-Za-z0-9_/.+=,~-]*:[A-Za-z0-9_/.+=,~@-]+' <<<"$test_label"; then
    echo "::warning::flake_sweep_issue: not a test label, skipped: $(head -c 200 <<<"$test_label")"
    continue
  fi
  title="Flake sweep: $test_label"
  # The rules and the place as code, the log in a fence: no mention, reference or markup in them reaches the issue.
  {
    echo "The flake sweep of $SWEEP was red for \`$test_label\` in $RUN_URL:"
    echo
    jq -r '.rules[] | "- `" + gsub("`"; "'"'"'") + "`"' "$tmp/one"
    echo
    echo "The end of the log of $(jq -r '.run | gsub("`"; "'"'"'")' "$tmp/one"):"
    echo
    echo '````text'
    jq -r '.log | gsub("`"; "'"'"'")' "$tmp/one"
    echo '````'
  } >"$tmp/text"
  number="$(jq -r --arg t "$title" '[.[] | select(.title == $t)][0].number // empty' "$tmp/open")"
  if [ -n "$number" ]; then
    gh issue comment "$number" --repo "$REPO" --body-file "$tmp/text" >/dev/null
    echo "flake_sweep_issue: $test_label: commented on #$number"
    continue
  fi
  {
    cat "$tmp/text"
    echo
    echo "Opened by \`flake_sweep_issue.sh\`: one issue per test label, and a comment for each later red sweep of it."
    echo "The sweeps only report: they never block a merge or a release. Close this when the test is fixed."
  } >"$tmp/body"
  gh issue create --repo "$REPO" --title "$title" --label "$label" --body-file "$tmp/body" >/dev/null
  echo "flake_sweep_issue: $test_label: opened an issue"
done
