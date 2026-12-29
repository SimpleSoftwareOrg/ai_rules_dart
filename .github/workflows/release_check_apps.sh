#!/usr/bin/env bash
# Stops a release while the real-app gate (real-apps.yaml) is red: each of its open issues has the label
# real-app-gate. Run by the job `proof` of dart-tag.yaml and flutter-tag.yaml before it starts anything.
#
# Usage: release_check_apps.sh [<accepted issues>]
#
# <accepted issues>: the numbers a person releases with all the same, separated by commas or spaces. They
# go into the run's summary. Exit 0: no other issue is open. Exit 1: one is, or GitHub gave no answer.
# Exit 2: the argument is no list of numbers.
#
# Env: REPO (owner/name), GH_TOKEN, jq.
set -o errexit -o nounset -o pipefail
: "${REPO:?release_check_apps: REPO is required}"
label=real-app-gate # issueLabel of rules_flutter/tools/real_apps/lib/report.dart

accepted="${1:-}"
if ! [[ "$accepted" =~ ^[0-9,\ #]*$ ]]; then
  echo "::error::accepted_issues is a list of issue numbers, such as 12,34"
  exit 2
fi
accepted=" ${accepted//[,#]/ } "

say() {
  echo "$*"
  [ -z "${GITHUB_STEP_SUMMARY:-}" ] || echo "- $*" >>"$GITHUB_STEP_SUMMARY"
}

if ! issues="$(gh issue list --repo "$REPO" --label "$label" --state open --limit 100 --json number,title,url)" ||
  ! open="$(jq -er 'if type == "array" then "ok", (.[] | "\(.number) \(.url) \(.title)") else error("no list") end' <<<"$issues")"; then
  echo "::error::GitHub did not say which issues with the label $label are open, so nothing is released: run this again"
  exit 1
fi

stop=0
while read -r number url title; do
  [ "$number" != ok ] || continue
  if [[ "$accepted" == *" $number "* ]]; then
    say "Released with the open issue $url ($title): accepted by the person who started this run"
    accepted="${accepted/ $number / }"
  else
    stop=1
    say "Stopped by the open issue $url ($title)"
    echo "::error::A real app does not build: $url ($title)"
  fi
done <<<"$open"
read -r -a unused <<<"$accepted"
[ "${#unused[@]}" -eq 0 ] || say "Accepted, but no open issue with the label $label: ${unused[*]}"
if [ "$stop" -ne 0 ]; then
  echo "Nothing was started or tagged. RELEASING.md, \"Real apps\", says how to get the issue closed, or name it in accepted_issues."
  exit 1
fi
say "Real apps: no other issue with the label $label is open"
