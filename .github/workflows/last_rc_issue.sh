#!/usr/bin/env bash
# Opens, comments on, or closes the tracking issues of the early-warning jobs of one workflow
# (`Dart CI` or `Flutter CI`) based on a completed run: one issue for its `last_rc*` jobs, label
# `last_rc`, and one for its jobs with Bazel's strict flags, label `strict-flags`. For each of the two:
#   - any red job (failure or timed_out): opens one issue with the label, or comments on the open
#     issue of that title;
#   - zero red jobs and at least one green one: closes any open issue of that title with a comment;
#   - all of them skipped (e.g. no RC > newest release): leaves issues untouched.
#
#   last_rc_issue.sh --run <id>
#
# Security: refuses runs whose head_sha is not an ancestor of `main` (so a tag
# named `main` or a non-main branch never files an issue), ignores cancelled runs,
# and matches open issues only by app/github-actions author + label + exact title.
#
# Env: REPO (owner/name), GH_TOKEN, RUN_URL, WORKFLOW (e.g. "Dart CI" / "Flutter CI"), jq.
set -o errexit -o nounset -o pipefail
: "${REPO:?last_rc_issue: REPO is required}" "${RUN_URL:?last_rc_issue: RUN_URL is required}"
: "${WORKFLOW:?last_rc_issue: WORKFLOW is required}"

if [ "${1:-}" != --run ] || [ -z "${2:-}" ]; then
  echo "usage: last_rc_issue.sh --run <id>" >&2
  exit 2
fi
run="$2"
[[ "$run" =~ ^[0-9]+$ ]] || { echo "last_rc_issue: not a run id: $run" >&2; exit 2; }

read -r sha ended < <(gh api "repos/$REPO/actions/runs/$run" --jq '"\(.head_sha) \(.conclusion)"')
main_sha="$(gh api "repos/$REPO/branches/main" --jq .commit.sha)"
[[ "$sha" =~ ^[0-9a-f]{40}$ && "$main_sha" =~ ^[0-9a-f]{40}$ ]] || {
  echo "last_rc_issue: no commit for run $run or main" >&2
  exit 1
}
case "$(gh api "repos/$REPO/compare/$sha...$main_sha" --jq .status)" in
  ahead | identical) ;;
  *)
    echo "last_rc_issue: run $run is of $sha, which is not on main's history; nothing reported"
    exit 0
    ;;
esac
if [ "$ended" = cancelled ]; then
  echo "last_rc_issue: run $run was cancelled; nothing reported"
  exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

gh api --paginate "repos/$REPO/actions/runs/$run/jobs?per_page=100&filter=latest" \
  --jq '.jobs[] | {name: .name, conclusion: .conclusion, url: .html_url}' | jq -s . >"$tmp/all"

# follow <label> <what it is called in texts> <the names of its jobs, a regular expression>
follow() {
  local label="$1" what="$2" jobs="$3" title="Bazel $2 failed ($WORKFLOW)" red_count green_count open_number
  jq --arg jobs "$jobs" '[.[] | select((.name | test($jobs)) and (.conclusion == "failure" or .conclusion == "timed_out"))]' "$tmp/all" >"$tmp/red"
  red_count="$(jq length "$tmp/red")"
  green_count="$(jq --arg jobs "$jobs" '[.[] | select((.name | test($jobs)) and .conclusion == "success")] | length' "$tmp/all")"

  gh issue list --repo "$REPO" --label "$label" --state open --limit 100 --json number,title,author \
    --jq '[.[] | select(.author.login == "app/github-actions")]' >"$tmp/open"
  open_number="$(jq -r --arg t "$title" '[.[] | select(.title == $t)][0].number // empty' "$tmp/open")"

  if [ "$red_count" -gt 0 ]; then
    gh label create "$label" --repo "$REPO" --force --color D93F0B \
      --description "Nightly Bazel $what job failed" >/dev/null
    {
      echo "The \`$what\` check of $WORKFLOW failed on \`${sha:0:9}\` in $RUN_URL:"
      echo
      jq -r '.[] | "- [\(.name | gsub("[\\[\\]`]"; ""))](\(.url | gsub("[()\\s]"; ""))) (\(.conclusion))"' "$tmp/red"
      echo
      echo "This check is non-blocking (\`continue-on-error: true\`): pull requests and releases never wait for it."
    } >"$tmp/body"
    if [ -n "$open_number" ]; then
      gh issue comment "$open_number" --repo "$REPO" --body-file "$tmp/body" >/dev/null
      echo "last_rc_issue: commented on #$open_number ($red_count failed)"
    else
      gh issue create --repo "$REPO" --title "$title" --label "$label" --body-file "$tmp/body" >/dev/null
      echo "last_rc_issue: opened '$title' ($red_count failed)"
    fi
  elif [ "$green_count" -gt 0 ]; then
    if [ -n "$open_number" ]; then
      gh issue close "$open_number" --repo "$REPO" >/dev/null \
        --comment "All \`$what\` jobs of $WORKFLOW passed ($green_count green) on \`${sha:0:9}\` in $RUN_URL. Closing."
      echo "last_rc_issue: closed #$open_number ($green_count passed)"
    else
      echo "last_rc_issue: $what: all green ($green_count passed) and no open issue"
    fi
  else
    echo "last_rc_issue: no $what jobs ran (all skipped); nothing to do"
  fi
}
follow last_rc last_rc "^(last_rc|Bazel last_rc)"
follow strict-flags "strict flags" "^(strict [(]part|Bazel strict flags)"
