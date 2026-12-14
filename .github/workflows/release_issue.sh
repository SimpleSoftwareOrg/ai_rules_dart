#!/usr/bin/env bash
# The one open issue of the automatic releases (auto-release.yaml): which steps failed, how often in
# a row, and what waits for a person. It is found by its label, which only people and workflows with
# write access can set, and by its author.
#
#   release_issue.sh state    prints {"<job>": {"failed": <times in a row>, "text": ...}, ...}, or {}
#                             without an open issue. auto_release.sh starts no job that failed 3
#                             times: closing the issue resets the counts.
#   release_issue.sh report   reads NEEDS, the `needs` context of the reporting job as JSON:
#                             a job that failed or was cancelled counts one up; one that
#                             succeeded is cleared, or noted when it set the output
#                             `attention`. A skipped one keeps its count of failures, but what
#                             waited for a person is cleared: `decide` asks for it no more.
#                             One that failed with the output `outage` (GitHub or Sigstore gave no
#                             answer) is no failure of ours: it counts nothing, and is noted only
#                             when the workflow has not passed for a day.
#                             Opens, updates or closes the issue. Comments when a job starts to
#                             fail, not for each failure after it, and when a person is asked
#                             for something new.
#
# Env: REPO (owner/name), GH_TOKEN, jq; `report` also RUN_URL and NEEDS. For the tests: NOW (seconds).
set -o errexit -o nounset -o pipefail
: "${REPO:?release_issue: REPO is required}"
label=auto-release
title="Automatic releases need attention"

issue="$(gh issue list --repo "$REPO" --label "$label" --state open --limit 20 --json number,body,author)"
issue="$(jq -c '[.[] | select(.author.login == "app/github-actions")][0] // empty' <<<"$issue")"
number=""
state='{}'
if [ -n "$issue" ]; then
  number="$(jq -r .number <<<"$issue")"
  # The state is in the body, as base64 in a comment; a body without it counts as no failure.
  state="$(jq -c '(.body | capture("<!-- state: (?<s>[A-Za-z0-9+/=]+) -->").s | @base64d | fromjson)? // {}' <<<"$issue")"
fi

case "${1:-}" in
  state)
    echo "$state"
    exit 0
    ;;
  report) ;;
  *)
    echo "usage: release_issue.sh state | report" >&2
    exit 2
    ;;
esac

: "${NEEDS:?release_issue: NEEDS is required}" "${RUN_URL:?release_issue: RUN_URL is required}"
long=false
if jq -e 'any(.[]; .result == "failure" and (.outputs.outage // "") != "")' <<<"$NEEDS" >/dev/null; then
  long="$(gh api "repos/$REPO/actions/workflows/auto-release.yaml/runs?branch=main&status=success&per_page=1" \
    --jq "(.workflow_runs[0].updated_at // \"1970-01-01T00:00:00Z\" | fromdateiso8601) < ${NOW:-$(date +%s)} - 86400")"
  echo "release_issue: GitHub or Sigstore gave no answer; not passed for more than a day: $long"
fi
new="$(jq -c --argjson old "$state" --arg url "$RUN_URL" --argjson long "$long" '
  (.decide.result == "success") as $decided
  | reduce to_entries[] as {key: $job, value: $n} ($old;
    if $n.result == "failure" and ($n.outputs.outage // "") != "" then
      if $long then .[$job] = {failed: 0, text: "\($n.outputs.outage), and this workflow has not passed for more than a day. Nothing is released or published until it can be checked. If both are up, look at who made the release and its files"} else . end
    elif $n.result == "failure" or $n.result == "cancelled" then
      .[$job] = {failed: ((.[$job].failed // 0) + 1), text: "\($n.result): \($url)"}
    elif $n.result == "success" then
      if ($n.outputs.attention // "") != "" then .[$job] = {failed: 0, text: $n.outputs.attention} else del(.[$job]) end
    elif $decided and .[$job].failed == 0 then del(.[$job])
    else . end)' <<<"$NEEDS")"

if [ "$new" = "$state" ]; then
  echo "release_issue: nothing new"
  exit 0
fi
if [ "$new" = '{}' ]; then
  gh issue close "$number" --repo "$REPO" --comment "Nothing is left to do: $RUN_URL"
  exit 0
fi

lines='"- **\(.key)**" + (if .value.failed > 0 then " failed \(.value.failed) time(s) in a row" else "" end) + ": \(.value.text)"'
body="$(mktemp)"
trap 'rm -f "$body"' EXIT
cat >"$body" <<MSG
<!-- state: $(jq -r '@base64' <<<"$new") -->
Written by \`auto-release.yaml\` (RELEASING.md, "Automatic releases"), which updates this list and closes the issue when it is empty.

$(jq -r "to_entries[] | $lines" <<<"$new")

A job that failed 3 times in a row is not started again while this issue is open. Fix the cause, then close the issue: that resets the counts.
MSG
if [ -z "$number" ]; then
  gh label create "$label" --repo "$REPO" --force --color D93F0B --description "The automatic releases need a person" >/dev/null
  gh issue create --repo "$REPO" --title "$title" --label "$label" --body-file "$body"
  exit 0
fi
gh issue edit "$number" --repo "$REPO" --body-file "$body" >/dev/null
fresh="$(jq -r --argjson old "$state" "to_entries[] | select(if .value.failed > 0 then (\$old[.key].failed // 0) == 0 else \$old[.key].text != .value.text end) | $lines" <<<"$new")"
[ -z "$fresh" ] || gh issue comment "$number" --repo "$REPO" --body "$fresh"
