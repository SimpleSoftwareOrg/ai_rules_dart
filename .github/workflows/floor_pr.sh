#!/usr/bin/env bash
# The floor pull request after a rules_dart release (RELEASING.md step 7): sets the rules_flutter
# floor on ai_rules_dart to the released version with `floor set`, commits it on a branch, refuses
# unless `floor verify` says the commit is exactly that change, pushes the branch and opens the
# pull request. With --merge it also merges it, once it is proven (below).
#
#   floor_pr.sh [--dry-run] [--merge] <version|tag>   e.g. 0.41.0, v0.41.0 or rules_dart-v0.41.0
#
# Idempotent: it does nothing, and says so, when main already has that floor (or a newer one), and
# it reuses an existing branch or pull request, whoever opened it. --dry-run does everything but
# the writes, and prints what it would do.
#
# What --merge proves before it merges, every time from the start, because anybody with write
# access can push to the branch, name a branch like it or open the pull request. Neither the name,
# the title, the author nor an earlier run counts:
#   1. the pull request goes from this repository's branch (not a fork's) to main;
#   2. its head is one commit on top of a commit of main, with exactly the message written here
#      (its `Changelog:` line goes into the release notes);
#   3. `floor verify` accepts that commit, so every workflow that ran on it is main's own;
#   4. the newest pull_request run of each workflow behind the required checks passed on that
#      commit. The runs are read, not the checks: anybody's workflow can post a check by name;
#   5. `floor verify` accepts what the merge makes of main as it is now.
# The release tool, and this script, are main's: the branch is fetched and never checked out.
# That proof stands for the agent's review of this one kind of change, so the script then sets the
# required status `Agent review` on that commit, unless a reviewer has judged it already. The merge
# names the commit, so GitHub refuses it when the branch has moved since.
#
# Two tokens. GH_TOKEN, the workflow's, does everything but two calls. PUBLISH_TOKEN, the
# maintainer's, opens the pull request (the enterprise forbids that to GitHub Actions, and a pull
# request by a person's token starts the pull_request workflows) and merges it (a merge by GH_TOKEN
# would start no push workflows on main, and rules_flutter would have no proof to release from).
# Without PUBLISH_TOKEN a person does those two steps; the script says so and goes on from there.
#
# What needs a person is printed as a warning and set as the step output `attention`; the exit
# code is 0 then. Env: REPO (owner/name), GH_TOKEN. Optional: PUBLISH_TOKEN, RUN_URL, FLOOR_TOOL
# (the release tool's command, default `bazel run //release:release --`, run in rules_dart/tools),
# FLOOR_BASE (default main), GITHUB_STEP_SUMMARY, GITHUB_OUTPUT.
set -o errexit -o nounset -o pipefail
export LC_ALL=C
publish_token="${PUBLISH_TOKEN:-}"
unset PUBLISH_TOKEN # no child process gets it but the two calls of as_maintainer

die() {
  echo "floor_pr: $*" >&2
  exit 1
}
note() {
  echo "floor_pr: $*"
  [ -z "${GITHUB_STEP_SUMMARY:-}" ] || echo "- $*" >>"$GITHUB_STEP_SUMMARY"
}

attention() { # something a person has to do: ends the script, without an error
  note "$*"
  echo "::warning title=floor pull request::$*"
  [ -z "${GITHUB_OUTPUT:-}" ] || echo "attention=$*" >>"$GITHUB_OUTPUT"
  exit 0
}
as_maintainer() { GH_TOKEN="$publish_token" gh "$@"; }

dry=false
merge=false
version=""
for a in "$@"; do
  case "$a" in
    --dry-run) dry=true ;;
    --merge) merge=true ;;
    -*) die "unknown option $a (usage: floor_pr.sh [--dry-run] [--merge] <version>)" ;;
    *) [ -z "$version" ] || die "one version only"; version="$a" ;;
  esac
done
version="${version#rules_dart-}"
version="${version#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "the version must look like 1.2.3, got '$version'"
: "${REPO:?floor_pr: REPO is required}"

repo="$(git rev-parse --show-toplevel)" || die "not inside a git checkout"
branch="release/floor-$version"
baseref="${FLOOR_BASE:-main}"
read -r -a tool <<<"${FLOOR_TOOL:-bazel run --ui_event_filters=-info --noshow_progress --show_result=0 //release:release --}"
compare="https://github.com/$REPO/compare/$baseref...$branch?expand=1"
title="chore(flutter): require ai_rules_dart $version"
message="$title

rules_flutter takes the floor of its ai_rules_dart dependency to the release
rules_dart-v$version. Written by \`floor set $version\`, as RELEASING.md step 7
prescribes, by the floor pull request automation.

Changelog: Requires \`ai_rules_dart\` $version or newer"
floor_tool() { (cd "$repo/rules_dart/tools" && "${tool[@]}" "$@"); }

[ -z "$(git -C "$repo" status --porcelain)" ] || die "the checkout has uncommitted changes"
git -C "$repo" fetch -q origin "$baseref" || die "git fetch origin $baseref failed"
base="$(git -C "$repo" rev-parse "origin/$baseref")"
git -C "$repo" checkout -q --detach "$base"

# The release must exist and be published: flutter-tag.yaml refuses a floor without one.
state="$(gh release view "rules_dart-v$version" --repo "$REPO" --json isDraft --jq '.isDraft')" ||
  die "no release rules_dart-v$version in $REPO (gh release view failed)"
[ "$state" = false ] || die "release rules_dart-v$version is a draft"

current="$(floor_tool floor check --root="$repo")" ||
  die "floor check fails on $baseref ($base): the floor is inconsistent there, fix it first"
if [ "$current" = "$version" ]; then
  note "main already requires ai_rules_dart $version: nothing to do"
  exit 0
fi
if [ "$(printf '%s\n%s\n' "$current" "$version" | sort -V | tail -n 1)" = "$current" ]; then
  note "main requires ai_rules_dart $current, newer than $version: nothing to do"
  exit 0
fi
pull="$(gh pr list --repo "$REPO" --head "$branch" --base "$baseref" --state open \
  --json number,url,headRefOid,isDraft,isCrossRepository --jq '[.[] | select(.isCrossRepository | not)][0] // empty')" ||
  die "gh pr list failed"

verify_floor() { # verify_floor <base> <head>: whether that change is exactly the floor change
  local out
  if out="$(floor_tool floor verify --base="$1" --head="$2" "$version" --root="$repo" 2>&1)"; then
    return 0
  fi
  echo "$out" >&2
  # The tool's own refusal, not a Bazel that failed to build or start it.
  grep -Fq "is not exactly" <<<"$out" || die "floor verify did not run"
  return 1
}
problem=""
prove_commit() { # prove_commit <commit>: points 2 and 3 of the header; sets problem when it fails
  local parent
  problem=""
  if [ "$(git -C "$repo" rev-list --max-count=2 "$base..$1")" != "$1" ] ||
    [ "$(git -C "$repo" rev-list --parents -n 1 "$1" | wc -w | tr -d ' ')" != 2 ]; then
    problem="$1 is not one commit on top of $baseref"
    return 0
  fi
  if [ "$(git -C "$repo" log -1 --format=%B "$1")" != "$message" ]; then
    problem="the message of $1 is not the one the automation writes"
    return 0
  fi
  parent="$(git -C "$repo" rev-parse "$1^")"
  verify_floor "$parent" "$1" || problem="$1 is not exactly the floor change (floor verify)"
}

# merge_pull: proves the open pull request and merges it; see the header.
merge_pull() {
  local number url head tree wf run status conclusion run_url state out
  number="$(jq -r .number <<<"$pull")"
  url="$(jq -r .url <<<"$pull")"
  head="$(jq -r .headRefOid <<<"$pull")"
  local redo="close it and delete the branch $branch, then the next run writes it again: $url"
  [ "$(jq -r .isDraft <<<"$pull")" = false ] || attention "the floor pull request is a draft, mark it ready: $url"
  git -C "$repo" fetch -q origin "refs/heads/$branch" || die "git fetch origin $branch failed"
  if [ "$(git -C "$repo" rev-parse FETCH_HEAD)" != "$head" ]; then
    note "the branch $branch moved just now: the next run looks at it again"
    return 0
  fi

  prove_commit "$head"
  [ -z "$problem" ] || attention "not merged: $problem; $redo"

  for wf in dart-ci.yaml flutter-ci.yaml pr-commit-messages.yaml; do
    run="$(gh api "repos/$REPO/actions/workflows/$wf/runs?event=pull_request&head_sha=$head&per_page=50" \
      --jq "[.workflow_runs[] | select(.head_sha == \"$head\" and .event == \"pull_request\" and .head_repository.full_name == \"$REPO\")]
        | max_by(.created_at) // {status: \"missing\"} | \"\(.status) \(.conclusion) \(.html_url)\"")" ||
      die "reading the runs of $wf failed"
    read -r status conclusion run_url <<<"$run"
    if [ "$status" != completed ]; then
      note "waiting for $wf on $head ($status)"
      return 0
    fi
    [ "$conclusion" = success ] || attention "not merged: $wf ended with '$conclusion' on the floor pull request $url: $run_url"
  done

  tree="$(git -C "$repo" merge-tree --write-tree "$base" "$head")" ||
    attention "not merged: it conflicts with $baseref; $redo"
  verify_floor "$base" "$tree" ||
    attention "not merged: merged into $baseref ($base) it is not exactly the floor change (floor verify); $redo"
  note "proven: $head is exactly \`floor set $version\`, also merged into $baseref ($base), and its three workflows passed"

  state="$(gh api "repos/$REPO/commits/$head/status" --jq '[.statuses[] | select(.context == "Agent review")][0].state // "none"')" ||
    die "reading the statuses of $head failed"
  case "$state" in
    none | success) ;;
    pending)
      note "waiting for the agent's review of $head"
      return 0
      ;;
    *) attention "not merged: the agent's review of $head ended with '$state': $url" ;;
  esac
  if [ "$dry" = true ]; then
    note "dry run: would set \`Agent review\` on $head and merge $url"
    return 0
  fi
  if [ "$state" = none ]; then
    gh api "repos/$REPO/statuses/$head" -f state=success -f context="Agent review" -f target_url="${RUN_URL:-$url}" \
      -f description="floor verify: exactly what floor set $version writes" >/dev/null || die "setting the status on $head failed"
  fi
  [ -n "$publish_token" ] || attention "proven, but there is no PUBLISH_TOKEN to merge it with: merge $url by hand"
  out="$(as_maintainer api -X PUT "repos/$REPO/pulls/$number/merge" -f merge_method=merge -f sha="$head" 2>&1)" ||
    die "GitHub refused to merge $url: $out"
  note "merged $url at $head"
}

if [ -n "$pull" ]; then
  if [ "$merge" = true ]; then
    merge_pull
  else
    note "the floor pull request for $version is already open ($(jq -r .url <<<"$pull")): nothing to do"
  fi
  exit 0
fi

reused=false
if git -C "$repo" ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1; then
  git -C "$repo" fetch -q origin "$branch" || die "git fetch origin $branch failed"
  head="$(git -C "$repo" rev-parse FETCH_HEAD)"
  reused=true
  note "branch $branch exists without a pull request: checking it ($head)"
else
  git -C "$repo" checkout -q -b "$branch"
  floor_tool floor set "$version" --root="$repo" || die "floor set $version failed"
  git -C "$repo" add -A rules_flutter
  git -C "$repo" -c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
    commit -q -m "$message"
  head="$(git -C "$repo" rev-parse HEAD)"
fi

prove_commit "$head"
if [ -n "$problem" ]; then
  [ "$reused" = true ] || die "refusing: $problem; nothing was pushed"
  attention "no pull request opened: $problem; delete the branch $branch, then the next run writes it again"
fi
files="$(git -C "$repo" diff --name-only "$head^" "$head" | wc -l | tr -d ' ')"
note "verdict: floor-only $version ($files files, $head)"

if [ "$dry" = true ]; then
  note "dry run: would push $branch and open the pull request"
  exit 0
fi

if [ "$reused" = false ]; then
  git -C "$repo" push -q origin "$head:refs/heads/$branch" || die "git push of $branch failed"
fi
[ -n "$publish_token" ] ||
  attention "the branch $branch is pushed and checked, but there is no PUBLISH_TOKEN to open its pull request with: open it at $compare"
body="Moves the \`ai_rules_dart\` floor of rules_flutter to $version, the release \`rules_dart-v$version\`.

Opened automatically by the release workflow (\`.github/workflows/floor_pr.sh\`, RELEASING.md step 7) with a token of the maintainer, not by hand. With the automatic releases on, the workflow merges it too, when its checks have passed and \`floor verify\` has proven the head commit again.

Verdict of \`floor verify\`: this diff is exactly what \`floor set $version\` writes on \`$baseref\` ($files files, same bytes), nothing else."
url="$(as_maintainer api "repos/$REPO/pulls" -f title="$title" -f head="$branch" -f base="$baseref" -f body="$body" --jq .html_url)" ||
  attention "the branch $branch is pushed and checked, but opening its pull request failed (is PUBLISH_TOKEN valid?): open it at $compare"
note "opened $url"
