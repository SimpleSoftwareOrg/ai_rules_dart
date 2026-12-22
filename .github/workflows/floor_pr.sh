#!/usr/bin/env bash
# The floor pull request after a rules_dart release (RELEASING.md step 7): sets the rules_flutter
# floor on ai_rules_dart to the released version with `floor set` (which also moves the examples'
# ai_rules_dart pin), commits it on a branch, refuses unless `floor verify` says the commit is exactly
# that change, and pushes the branch. With --module=rules_flutter it instead moves the examples'
# ai_rules_flutter pin to that release with `examples set` and verifies it with `examples verify`.
# With --merge it also proves an open pull request of that branch (below).
#
#   floor_pr.sh [--dry-run] [--merge] [--module=rules_dart|rules_flutter] <version|tag>
#     e.g. 0.41.0, v0.41.0 or rules_dart-v0.41.0
#
# It neither opens nor merges the pull request: both take the maintainer's token (PUBLISH_TOKEN),
# which must not be in a job that runs Bazel or anything else from outside: every process of a job can
# read its environment. So the script only says what to do, as step outputs, and the second job of
# dart-floor-pr.yaml does it, after it has looked again at what can have changed since:
#   action    open | merge, or not set when there is nothing to do
#   version, sha   the version, and the proven commit: the branch's head
#   number, base   for merge: the pull request, and the commit of main that the proof holds for
#
# Idempotent: it does nothing, and says so, when main already has that floor (or a newer one), and
# it reuses an existing branch or pull request, whoever opened it. A pull request that was closed
# stays closed as long as its branch is there. --dry-run does everything but the writes.
#
# The release must be this repository's own (release_check.sh). What --merge proves, every time from
# the start, because anybody with write access can push to the branch, name a branch like it or open
# the pull request. Neither the name, the title, the author nor an earlier run counts:
#   1. the pull request goes from this repository's branch (not a fork's) to main;
#   2. its head is one commit on top of a commit of main, with exactly the message written here
#      (its `Changelog:` line goes into the release notes);
#   3. `floor verify` accepts that commit, so every workflow that ran on it for main is main's own;
#   4. the newest pull_request run of each workflow behind the required checks passed on that commit
#      and branch. The runs are read, not the checks: anybody's workflow can post a check by name.
#      A run does not say which pull request started it, and one into another base runs that
#      base's workflows. So no pull request of the branch may ever have had another base than main;
#   5. `floor verify` accepts what the merge makes of main as it is now.
# The release tool, and this script, are main's: the branch is fetched and never checked out.
# That proof stands for the agent's review of this one kind of change, so the script then sets the
# required status `Agent review` on that commit, unless a reviewer has judged it already.
#
# What needs a person is printed as a warning and set as the step output `attention`; the exit
# code is 0 then. A wait becomes one when the pull request is open for longer than a day.
# Env: REPO (owner/name), GH_TOKEN. Optional: RUN_URL, FLOOR_TOOL (the release tool's command, default
# `bazel run //release:release --`, run in rules_dart/tools), FLOOR_BASE (default main), NOW
# (seconds), GITHUB_STEP_SUMMARY, GITHUB_OUTPUT.
set -o errexit -o nounset -o pipefail
export LC_ALL=C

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
todo() { # todo <action> <name=value>...: what the job with the token has to do
  local line
  for line in "action=$1" "version=$version" "${@:2}"; do
    echo "floor_pr: $line"
    [ -z "${GITHUB_OUTPUT:-}" ] || echo "$line" >>"$GITHUB_OUTPUT"
  done
}

dry=false
merge=false
version=""
module="${MODULE:-rules_dart}"
for a in "$@"; do
  case "$a" in
    --dry-run) dry=true ;;
    --merge) merge=true ;;
    --module=*) module="${a#--module=}" ;;
    -*) die "unknown option $a (usage: floor_pr.sh [--dry-run] [--merge] [--module=rules_dart|rules_flutter] <version>)" ;;
    *) [ -z "$version" ] || die "one version only"; version="$a" ;;
  esac
done
version="${version#rules_dart-}"
version="${version#rules_flutter-}"
version="${version#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "the version must look like 1.2.3, got '$version'"
[[ "$module" =~ ^rules_(dart|flutter)$ ]] || die "the module must be rules_dart or rules_flutter, got '$module'"
: "${REPO:?floor_pr: REPO is required}"
if [ "$module" != rules_dart ]; then
  [ -z "${GITHUB_OUTPUT:-}" ] || echo "module=$module" >>"$GITHUB_OUTPUT"
fi

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(git rev-parse --show-toplevel)" || die "not inside a git checkout"
baseref="${FLOOR_BASE:-main}"
read -r -a tool <<<"${FLOOR_TOOL:-bazel run --ui_event_filters=-info --noshow_progress --show_result=0 //release:release --}"
if [ "$module" = rules_dart ]; then
  branch="release/floor-$version"
  title="chore(flutter): require ai_rules_dart $version"
  message="$title

rules_flutter takes the floor of its ai_rules_dart dependency to the release
rules_dart-v$version. Written by \`floor set $version\`, as RELEASING.md step 7
prescribes, by the floor pull request automation.

Changelog: Requires \`ai_rules_dart\` $version or newer"
else
  branch="release/examples-$version"
  title="chore(flutter): point examples at rules_flutter $version"
  message="$title

The examples pin the release rules_flutter-v$version for ai_rules_flutter,
with the sha256 digest GitHub records for its archive. Written by the release
automation.

Changelog: skip"
fi
floor_tool() { (cd "$repo/rules_dart/tools" && "${tool[@]}" "$@"); }

[ -z "$(git -C "$repo" status --porcelain)" ] || die "the checkout has uncommitted changes"
# Full names here and below: a tag called `main` or `origin/main` must not stand in for main.
git -C "$repo" fetch -q --no-tags origin "+refs/heads/$baseref:refs/remotes/origin/$baseref" || die "git fetch origin $baseref failed"
base="$(git -C "$repo" rev-parse "refs/remotes/origin/$baseref")"
git -C "$repo" checkout -q --detach "$base"

rc=0
refusal="$(cd "$repo" && GITHUB_OUTPUT="" bash "$here/release_check.sh" "$module" "$module-v$version" 2>&1 >/dev/null)" || rc=$?
case "$rc" in
  0) ;;
  3)
    if [ "$module" = rules_dart ]; then
      attention "no floor for rules_dart $version: $(tail -n 1 <<<"$refusal"); if the release is right, write the floor by hand (RELEASING.md step 7)"
    else
      attention "no example update for rules_flutter $version: $(tail -n 1 <<<"$refusal")"
    fi
    ;;
  *)
    [ -z "${GITHUB_OUTPUT:-}" ] || echo "outage=the release $module-v$version could not be checked: GitHub or Sigstore did not answer" >>"$GITHUB_OUTPUT"
    echo "::error title=floor pull request::no floor yet: the release $module-v$version could not be checked, GitHub or Sigstore did not answer; run this job again"
    die "$refusal"
    ;;
esac

if [ "$module" = rules_dart ]; then
  current="$(floor_tool floor check --root="$repo")" ||
    die "floor check fails on $baseref ($base): the floor is inconsistent there, fix it first"
else
  current="$(floor_tool examples current --root="$repo" --module="$module")" ||
    die "examples current fails on $baseref ($base)"
fi
if [ "$current" = "$version" ]; then
  if [ "$module" = rules_dart ]; then
    note "main already requires ai_rules_dart $version: nothing to do"
  else
    note "main examples already name $module $version: nothing to do"
  fi
  exit 0
fi
if [ -n "$current" ] && [ "$(printf '%s\n%s\n' "$current" "$version" | sort -V | tail -n 1)" = "$current" ]; then
  if [ "$module" = rules_dart ]; then
    note "main requires ai_rules_dart $current, newer than $version: nothing to do"
  else
    note "main examples name $module $current, newer than $version: nothing to do"
  fi
  exit 0
fi

# The sha256 SRI integrity of the released module archive, from the digest GitHub records for
# the release asset. The README quick-start and examples archive_overrides name it beside the
# release version.
release_integrity() {
  local tag="$module-v$version" archive="$module-v$version.tar.gz" digest hex b64
  digest="$(gh api "repos/$REPO/releases/tags/$tag" \
    --jq "[.assets[]? | select(.name == \"$archive\") | .digest][0] // empty")" ||
    die "cannot read the release $tag from the GitHub API for the integrity of $archive"
  if [[ ! "$digest" =~ ^sha256:([0-9a-fA-F]{64})$ ]]; then
    die "the release $tag records no sha256 digest for $archive (got '${digest:-nothing}'); cannot rewrite the archive_override integrity"
  fi
  hex="${BASH_REMATCH[1]}"
  hex="$(tr 'A-F' 'a-f' <<<"$hex")"
  b64="$(printf '%s' "$hex" | xxd -r -p | base64 | tr -d '\n')" ||
    die "cannot convert the $tag digest to the archive_override integrity"
  [ -n "$b64" ] || die "the $tag digest for $archive is empty"
  printf 'sha256-%s\n' "$b64"
}

# Every pull request there ever was of the branch, one object a line. The API lists none of a fork's
# here unless the fork is in the same organization.
pulls_of_branch() {
  gh api --paginate "repos/$REPO/pulls?state=all&head=${REPO%%/*}:$branch&per_page=100" \
    --jq ".[] | select(.head.repo.full_name == \"$REPO\") | {number, url: .html_url, state, draft, merged: (.merged_at != null), head: .head.sha, base: .base.ref, created: .created_at} | tojson"
}
pulls="$(pulls_of_branch)" || die "listing the pull requests of $branch failed"
pull="$(jq -cn --arg base "$baseref" 'first(inputs | select(.state == "open" and .base == $base))' <<<"$pulls")"

verify_floor() { # verify_floor <base> <head>: whether that change is exactly the release change
  local out what="floor" cmd
  if [ "$module" = rules_dart ]; then
    cmd=(floor verify --base="$1" --head="$2" "$version" --integrity="$integrity" --root="$repo")
  else
    what="examples"
    cmd=(examples verify --base="$1" --head="$2" "$version" --module="$module" --integrity="$integrity" --root="$repo")
  fi
  if out="$(floor_tool "${cmd[@]}" 2>&1)"; then
    return 0
  fi
  echo "$out" >&2
  # The tool's own refusal, not a Bazel that failed to build or start it.
  grep -Fq "is not exactly" <<<"$out" || die "$what verify did not run"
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

waiting() { # waiting <what for>: nothing to do yet; after a day of it a person has to look
  note "waiting for $1"
  if jq -e --argjson now "${NOW:-$(date +%s)}" '$now - (.created | fromdateiso8601) > 86400' <<<"$pull" >/dev/null; then
    attention "the floor pull request $(jq -r .url <<<"$pull") is open for more than a day and still waits for $1"
  fi
  exit 0
}

# merge_pull: proves the open pull request; see the header.
merge_pull() {
  local number url head tree wf run status conclusion run_url state other base_of_other events
  number="$(jq -r .number <<<"$pull")"
  url="$(jq -r .url <<<"$pull")"
  head="$(jq -r .head <<<"$pull")"
  local redo="close it and delete the branch $branch, then the next run writes it again: $url"
  [ "$(jq -r .draft <<<"$pull")" = false ] || attention "the floor pull request is a draft, mark it ready: $url"
  git -C "$repo" fetch -q --no-tags origin "refs/heads/$branch" || die "git fetch origin $branch failed"
  if [ "$(git -C "$repo" rev-parse FETCH_HEAD)" != "$head" ]; then
    waiting "its branch, which moved just now"
  fi

  prove_commit "$head"
  [ -z "$problem" ] || attention "not merged: $problem; $redo"

  for wf in dart-ci.yaml flutter-ci.yaml pr-commit-messages.yaml; do
    run="$(gh api "repos/$REPO/actions/workflows/$wf/runs?event=pull_request&head_sha=$head&per_page=50" \
      --jq "[.workflow_runs[] | select(.head_sha == \"$head\" and .event == \"pull_request\" and .head_repository.full_name == \"$REPO\")]
        | map(select(.head_branch == \"$branch\")) | max_by(.created_at) // {status: \"missing\"} | \"\(.status) \(.conclusion) \(.html_url)\"")" ||
      die "reading the runs of $wf failed"
    read -r status conclusion run_url <<<"$run"
    if [ "$status" != completed ]; then
      waiting "$wf on $head ($status)"
    fi
    [ "$conclusion" = success ] || attention "not merged: $wf ended with '$conclusion' on the floor pull request $url: $run_url"
  done
  # Read after the runs: a pull request that is opened later started none of them.
  pulls="$(pulls_of_branch)" || die "listing the pull requests of $branch failed"
  while IFS=$'\t' read -r other base_of_other; do
    events="$(gh api --paginate "repos/$REPO/issues/$other/timeline?per_page=100" --jq '.[].event')" ||
      die "reading the timeline of #$other failed"
    if [ "$base_of_other" != "$baseref" ] || grep -Eq '^(base_ref_|automatic_base_change_)' <<<"$events"; then
      attention "not merged: #$other, a pull request of $branch, has or had another base than $baseref, so the runs on $head may be of other workflows than $baseref's; read them and merge $url by hand"
    fi
  done < <(jq -r '[.number, .base] | @tsv' <<<"$pulls")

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
      waiting "the agent's review of $head"
      ;;
    *) attention "not merged: the agent's review of $head ended with '$state': $url" ;;
  esac
  if [ "$dry" = true ]; then
    note "dry run: would set \`Agent review\` on $head and have $url merged"
    return 0
  fi
  if [ "$state" = none ]; then
    gh api "repos/$REPO/statuses/$head" -f state=success -f context="Agent review" -f target_url="${RUN_URL:-$url}" \
      -f description="floor verify: exactly what floor set $version writes" >/dev/null || die "setting the status on $head failed"
  fi
  todo merge "sha=$head" "number=$number" "base=$base"
}

if [ -n "$pull" ]; then
  if [ "$merge" = true ]; then
    integrity="$(release_integrity)" || exit 1
    merge_pull
  else
    note "the floor pull request for $version is already open ($(jq -r .url <<<"$pull")): nothing to do"
  fi
  exit 0
fi

integrity="$(release_integrity)" || exit 1
reused=false
heads="$(git -C "$repo" ls-remote origin "refs/heads/$branch")" || die "git ls-remote origin $branch failed"
if grep -Eq "[[:space:]]refs/heads/${branch//./[.]}\$" <<<"$heads"; then # ls-remote also lists x/refs/heads/$branch
  git -C "$repo" fetch -q --no-tags origin "refs/heads/$branch" || die "git fetch origin $branch failed"
  head="$(git -C "$repo" rev-parse FETCH_HEAD)"
  reused=true
  closed="$(jq -r --arg head "$head" 'select(.state == "closed" and (.merged | not) and .head == $head) | .url' <<<"$pulls" | head -n 1)"
  [ -z "$closed" ] ||
    attention "the floor pull request $closed was closed without a merge, so it stays closed: reopen it, or delete the branch $branch to have it written again"
  note "branch $branch exists without an open pull request: checking it ($head)"
else
  git -C "$repo" checkout -q -b "$branch"
  if [ "$module" = rules_dart ]; then
    floor_tool floor set "$version" --integrity="$integrity" --root="$repo" || die "floor set $version failed"
    git -C "$repo" add -A rules_flutter
    [ ! -d "$repo/rules_dart" ] || git -C "$repo" add -A rules_dart
    [ ! -d "$repo/examples" ] || git -C "$repo" add -A examples
  else
    floor_tool examples set "$version" --module="$module" --integrity="$integrity" --root="$repo" ||
      die "examples set $version failed"
    git -C "$repo" add -A examples
  fi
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
  note "dry run: would push $branch and have its pull request opened"
  exit 0
fi

if [ "$reused" = false ]; then
  git -C "$repo" push -q origin "$head:refs/heads/$branch" || die "git push of $branch failed"
fi
todo open "sha=$head"
