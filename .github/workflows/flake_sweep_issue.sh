#!/usr/bin/env bash
# Files what a red flake sweep found (flake_sweep_check.py --report) as issues: one open issue per test label, titled
# "Flake sweep: <label>", with the label `flake-sweep`. A label that has one gets a comment, so a test that stays red
# is one issue with a comment per red sweep. Only issues that GitHub Actions opened count, found by their exact title.
# Close an issue when its test is fixed; the next red sweep of that label opens a new one. The sweeps never block a
# release (RELEASING.md, "Where CI runs").
#
#   flake_sweep_issue.sh [--run <id>] <dir>   reads every problems.json under <dir>; none is nothing to do.
#     --run first checks the run: nothing is done when its commit is not on main's history (a tag named `main` is not
#     main) or the run was cancelled, but for the nightly: a sweep that runs into its time limit cancels that run, and
#     no newer run took its place. Then it downloads into <dir> the run's artifacts flake-sweep-*-report*, and adds
#     each sweep job that failed without leaving its artifact (a timeout, a build failure, no build events): that job
#     gets an issue of its own, "Flake sweep: <job> left no report", so a red sweep is never silent.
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

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
if [ -n "$run" ]; then
  [[ "$run" =~ ^[0-9]+$ ]] || { echo "flake_sweep_issue: not a run id: $run" >&2; exit 2; }
  read -r sha ended event < <(gh api "repos/$REPO/actions/runs/$run" --jq '"\(.head_sha) \(.conclusion) \(.event)"')
  # The branch, not the name `main`, which a tag can carry too; its commit by the branches endpoint.
  main_sha="$(gh api "repos/$REPO/branches/main" --jq .commit.sha)"
  [[ "$sha" =~ ^[0-9a-f]{40}$ && "$main_sha" =~ ^[0-9a-f]{40}$ ]] || { echo "flake_sweep_issue: no commit for run $run or main" >&2; exit 1; }
  # base...head is `ahead` or `identical` exactly when the run's commit is on main's history.
  case "$(gh api "repos/$REPO/compare/$sha...$main_sha" --jq .status)" in
    ahead | identical) ;;
    *)
      echo "flake_sweep_issue: run $run is of $sha, which is not on main's history; nothing reported"
      exit 0
      ;;
  esac
  if [ "$ended" = cancelled ] && [ "$event" != schedule ]; then
    echo "flake_sweep_issue: run $run was cancelled; nothing reported"
    exit 0
  fi
  names="$(gh api --paginate "repos/$REPO/actions/runs/$run/artifacts?per_page=100" \
    --jq '.artifacts[] | select(.expired | not) | .name | select(test("^flake-sweep-[a-z]+-report(-part-[0-9]+)?$"))')"
  for name in $names; do
    gh run download "$run" --repo "$REPO" --name "$name" --dir "$dir/$name"
  done
  # Each red sweep job and the artifact it leaves when its check got to write one.
  gh api --paginate "repos/$REPO/actions/runs/$run/jobs?per_page=100&filter=latest" --jq '.jobs[]
    | select(.name | test("^((full / )?flake-sweep(-nightly( [(]part [0-9]+[)])?| [(]part [0-9]+[)])|Flake sweep [(]root unit tests, part [0-9]+[)])$"))
    | select(.conclusion == "failure" or .conclusion == "timed_out" or .conclusion == "cancelled")
    | [.name, .conclusion, .html_url] | @tsv' >"$tmp/red"
  mkdir -p "$dir/no-report"
  while IFS=$'\t' read -r job ended url; do
    case "$job" in
      *flake-sweep-nightly) artifact=flake-sweep-nightly-report ;;
      *flake-sweep-nightly" (part "*) artifact="flake-sweep-nightly-report-part-$(sed 's/.*(part \([0-9]*\))$/\1/' <<<"$job")" ;;
      "Flake sweep ("*) artifact=none ;; # flutter-ci.yaml's sweep keeps no report: its red job is the report
      *) artifact="flake-sweep-push-report-part-$(sed 's/.*(part \([0-9]*\))$/\1/' <<<"$job")" ;;
    esac
    [ ! -d "$dir/$artifact" ] || continue
    jq -n --arg job "$job" --arg ended "$ended" --arg url "$url" \
      '{label: $job, job: true, rules: ["the job ended \($ended) and left no report: a time limit, a build failure, or no build events"], run: $url, log: ""}'
  done <"$tmp/red" | jq -s . >"$dir/no-report/problems.json"
fi

find "$dir" -name problems.json -type f -exec cat {} + 2>/dev/null | jq -s 'add // [] | group_by(.label)
  | map({label: .[0].label, job: (.[0].job // false), rules: ([.[].rules[]] | unique), run: .[0].run, log: .[0].log})' >"$tmp/problems"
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
  if [ "$(jq -r .job "$tmp/one")" = true ]; then
    # A sweep job of the run, by the name the filter above matched, nothing else, goes into a title.
    if ! grep -Eqx '(full / )?flake-sweep(-nightly( [(]part [0-9]+[)])?| [(]part [0-9]+[)])|Flake sweep [(]root unit tests, part [0-9]+[)]' <<<"$test_label"; then
      echo "::warning::flake_sweep_issue: not a sweep job, skipped: $(head -c 200 <<<"$test_label")"
      continue
    fi
    title="Flake sweep: the job $test_label left no report"
    {
      echo "The flake sweep of $SWEEP was red in $RUN_URL, and its job left no report of a test:"
      echo
      jq -r '.rules[] | "- `" + gsub("`"; "'"'"'") + "`"' "$tmp/one"
      echo
      echo "Its log: $(jq -r .run "$tmp/one")"
    } >"$tmp/text"
  else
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
  fi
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
