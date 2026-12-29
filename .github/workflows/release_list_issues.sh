#!/usr/bin/env bash
# Names the open issues that our own automation opened (a red main, a flake sweep, last_rc, a new SDK), so
# that whoever releases reads them first. Run by the job `proof` of dart-tag.yaml and flutter-tag.yaml. It
# never stops a release: exit 0 always, and a warning when GitHub gave no answer. The issues of the real-app
# gate are not here: release_check_apps.sh stops the release for those.
#
# By the REST API's `creator`: `gh issue list --author app/github-actions` finds none, and says so without
# an error.
#
# Env: REPO (owner/name), GH_TOKEN, jq.
set -o errexit -o nounset -o pipefail
: "${REPO:?release_list_issues: REPO is required}"

say() {
  echo "$*"
  [ -z "${GITHUB_STEP_SUMMARY:-}" ] || echo "$*" >>"$GITHUB_STEP_SUMMARY"
}

if ! issues="$(gh api --paginate "repos/$REPO/issues?state=open&creator=github-actions%5Bbot%5D&per_page=100")" ||
  ! open="$(jq -ers 'if length > 0 and all(.[]; type == "array") then "ok", (add | sort_by(.updated_at) | reverse | .[]
      | select((.pull_request | not) and ([.labels[].name] | index("real-app-gate") | not))
      | "- \(.html_url) \(.title | gsub("[\\r\\n]"; " ")) (last change \(.updated_at[0:10]))") else error("no list") end' <<<"$issues")"; then
  echo "::warning::GitHub did not say which issues of our own automation are open: read them before the tag (RELEASING.md, \"Before the first tag\")"
  exit 0
fi
open="${open#ok}"
if [ -z "$open" ]; then
  say "Issues of our own automation: none is open"
  exit 0
fi
say "Issues of our own automation that are open. They stop nothing; is one of them about this release?"
say "$open"
echo "::notice::$(grep -c '^- ' <<<"$open") issues of our own automation are open: the summary of this run lists them"
