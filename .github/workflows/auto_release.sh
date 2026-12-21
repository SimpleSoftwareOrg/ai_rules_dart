#!/usr/bin/env bash
# Decides the next step of the automatic releases (auto-release.yaml; RELEASING.md, "Automatic
# releases"). It only reads, so it can be run by hand at any time to see what the workflow would do:
#
#   GH_TOKEN="$(gh auth token)" REPO=SimpleSoftwareOrg/ai_rules_dart .github/workflows/auto_release.sh
#
# Every run works the answer out again from the tags, the releases, main and the registry. No run
# hands anything to the next one, so a run that was lost or repeated changes nothing. One module is
# released per run; the next run sees its tag.
#
# Outputs (to GITHUB_OUTPUT when it is set, each one always, empty for "nothing to do"):
#   module, version, sha   release this module as this version from this commit
#   floor                  the rules_dart version whose floor commit main still lacks
#   examples               the rules_flutter version main's examples still miss
#   dart_tag, flutter_tag  the release to publish to the registry
#   attention              what waits for a person
#   outage                 only when it fails: GitHub or Sigstore gave no answer about a release
#
# The commit: the newest one on main since the module's last tag that is proven for both its CI and
# its Full workflow. Proven for one workflow means:
#   - its newest push run and its newest nightly run on the commit both passed, where it has them,
#     and it has at least one of the two (a cancelled run counts as none);
#   - when no nightly ran on the commit itself: the last nightly before it and the first one after
#     it both passed. The four nightlies start hours apart and main moves between them, so one
#     commit rarely has a nightly of both workflows. A red nightly so rules out every commit since
#     the last green one, and no commit is released before a nightly has seen it;
#   - it is newer than every commit whose cold dispatch failed or was cancelled (the tag workflow gets a cold run of the
#     commit before it tags). So a red one is not tried again, and the next proven commit of main is.
#
# The order: rules_dart X, the floor commit for X, rules_flutter with the floor X, the next rules_dart.
#   - rules_dart waits until some rules_flutter release has the floor X.
#   - rules_flutter is released only from a commit whose floor is X. When a release with that floor
#     exists already, it lets an unreleased change of rules_dart go first.
#   - Both waits end after WAIT_DAYS, so a module that stays red does not stop the other one.
#
# Only this repository's own releases count (release_check.sh). When the newest release of a module is
# not one, or its newest tag is not on main, nothing at all is done until a person has looked: the
# next version and the floor would follow from it.
#
# No wait is silent for ever: changes of a module that are on main for OVERDUE_DAYS without a release
# are reported, and so is a registry entry that is merged but not served a day later.
#
# Env: REPO, GH_TOKEN. BCR_PUBLISH_ENABLED=true turns the registry part on.
# For the tests: RELEASE_TOOL (the release tool's command), NOW (seconds), BCR_URL.
set -o errexit -o nounset -o pipefail
export LC_ALL=C
: "${REPO:?auto_release: REPO is required}"

WAIT_DAYS=3
OVERDUE_DAYS=5 # a release of each module in turn, and their nightlies, fit in
MAX_FAILURES=3
REGISTRY=bazelbuild/bazel-central-registry
FORK_OWNER=Mivr # owns the registry fork (dart-publish.yaml) and opens the pull requests there
BCR_URL="${BCR_URL:-https://bcr.bazel.build}"
now="${NOW:-$(date +%s)}"

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(git rev-parse --show-toplevel)"
read -r -a tool <<<"${RELEASE_TOOL:-bazel run --ui_event_filters=-info --noshow_progress --show_result=0 //release:release --}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

say() {
  echo "auto_release: $*" >&2
  [ -z "${GITHUB_STEP_SUMMARY:-}" ] || echo "- $*" >>"$GITHUB_STEP_SUMMARY"
}
attention=""
needs_person() { # the text goes to the issue, which comments when it changes: no dates, no counters
  say "$*"
  attention="$attention${attention:+; }$*"
}
output() {
  echo "$1=$2"
  [ -z "${GITHUB_OUTPUT:-}" ] || echo "$1=$2" >>"$GITHUB_OUTPUT"
}
newest() { sort -V | tail -n 1; }                                          # of the versions on stdin
newer() { [ "$1" != "$2" ] && [ "$(printf '%s\n' "$1" "$2" | newest)" = "$1" ]; } # newer <a> <b>
days_since() { echo $((now / 86400 - $1 / 86400)); } # UTC calendar days since a time
released() { sed -n "s/^$1-v//p" "$tmp/published"; } # versions of a module with a published release
# genuine <tag>: whether that release is our own; a person has to look when it is not. Without an answer
# the script ends: nothing is done until the next run, and release_issue.sh says so after a day.
genuine() {
  local rc=0 reason
  reason="$(cd "$repo" && GITHUB_OUTPUT="" bash "$here/release_check.sh" "${1%-v*}" "$1" 2>&1 >/dev/null)" || rc=$?
  [ "$rc" -ne 0 ] || return 0
  if [ "$rc" -ne 3 ]; then
    echo "$reason" >&2
    output outage "the release $1 could not be checked: GitHub or Sigstore did not answer" >&2
    exit 1
  fi
  needs_person "the release $1 is not used: $(tail -n 1 <<<"$reason")"
  return 1
}
floor_at() { # the floor of rules_flutter on rules_dart at a commit
  git -C "$repo" show "$1:rules_flutter/MODULE.bazel" |
    sed -n 's/^bazel_dep(name = "ai_rules_dart", version = "\([^"]*\)".*/\1/p' | head -n 1
}
tag_date() { git -C "$repo" for-each-ref --format='%(creatordate:unix)' "refs/tags/$1"; }
newest_tag() { git -C "$repo" tag --list "$1-v*" | sed -nE "s/^$1-v([0-9]+\.[0-9]+\.[0-9]+)$/\1/p" | newest; }
next_version() { # next_version <module> <commit>: empty without an unreleased Changelog entry
  (cd "$repo/rules_dart/tools" &&
    "${tool[@]}" next --root="$repo" --module="$1" --to="$2" --published="$tmp/published")
}
held() { # held <job> <what>: true, and says so, when the job failed too often (release_issue.sh)
  jq -e --arg job "$1" --argjson max "$MAX_FAILURES" '(.[$job].failed // 0) >= $max' <<<"$failures" >/dev/null || return 1
  say "$2: held, it failed $MAX_FAILURES times in a row (see the open auto-release issue)"
}

failures="$(bash "$here/release_issue.sh" state)"
# Full names here and below: a branch or tag called `main` or `origin/main` must not stand in for main.
git -C "$repo" fetch -q --tags origin "+refs/heads/main:refs/remotes/origin/main"
git -C "$repo" rev-list --first-parent --max-count=400 refs/remotes/origin/main >"$tmp/main"
gh api --paginate "repos/$REPO/releases?per_page=100" \
  --jq '.[] | select(.draft | not) | .tag_name | select(test("^rules_(dart|flutter)-v[0-9]+[.][0-9]+[.][0-9]+$"))' >"$tmp/published"

# proven <module> <version>: the proven commits (see above) after that release, newest first.
proven() {
  local wf event
  for wf in "${1#rules_}-ci" "${1#rules_}-full"; do
    # The runs that release_gate.sh reads.
    gh api "repos/$REPO/actions/workflows/$wf.yaml/runs?event=workflow_dispatch&per_page=100" \
      --jq '.workflow_runs[] | select((.display_title | test(" [(]cold[)]$")) and (.head_sha as $sha | .head_branch | ltrimstr("refs/tags/") | . == "main" or . == "cold/'"$1"'-" + $sha))
        | {sha: .head_sha, status, conclusion, at: .created_at}' | jq -s . >"$tmp/$wf.cold.json"
    # A partial Full run (a dispatch with `legs`) is no push or nightly, so the events leave it out.
    for event in push schedule; do
      gh api "repos/$REPO/actions/workflows/$wf.yaml/runs?branch=main&event=$event&per_page=100" \
        --jq '.workflow_runs[] | {sha: .head_sha, event, status, conclusion, at: .created_at}'
    done | jq -s . >"$tmp/$wf.json"
  done
  git -C "$repo" rev-list --first-parent "refs/tags/$1-v$2..refs/remotes/origin/main" | jq -Rrn \
    --rawfile main "$tmp/main" \
    --slurpfile ci "$tmp/${1#rules_}-ci.json" --slurpfile full "$tmp/${1#rules_}-full.json" \
    --slurpfile cold_ci "$tmp/${1#rules_}-ci.cold.json" --slurpfile cold_full "$tmp/${1#rules_}-full.cold.json" '
    ($main | split("\n") | to_entries | map({key: .value, value: .key}) | from_entries) as $place
    # Per commit and event the newest run that was not cancelled; a run in progress is not "success".
    | def newest_runs: map(select(.conclusion != "cancelled" and $place[.sha] != null))
        | group_by([.sha, .event]) | map(max_by(.at) | .place = $place[.sha] | .ok = (.conclusion == "success"));
      def proves($sha): . as $runs
        | [$runs[] | select(.sha == $sha)] as $own
        | ([$runs[] | select(.event == "schedule" and .status == "completed")]) as $nights
        | ($own | length > 0 and all(.ok))
          and (any($own[]; .event == "schedule")
            or (([$nights[] | select(.place < $place[$sha])] | max_by(.place) | .ok) == true
              and ([$nights[] | select(.place > $place[$sha])] | min_by(.place) | .ok) == true));
      # The place of the newest commit without a green cold dispatch whose newest one ended.
      def red: map(select($place[.sha] != null)) | group_by(.sha)
        | map(select(all(.conclusion != "success") and (max_by(.at) | .status == "completed")) | $place[.[0].sha]);
      (($cold_ci[0] | red) + ($cold_full[0] | red) | min) as $red
    | ($ci[0] | newest_runs) as $c | ($full[0] | newest_runs) as $f
    | inputs | select($red == null or $place[.] < $red) | select(. as $sha | ($c | proves($sha)) and ($f | proves($sha)))'
}

# candidate <module>: sets sha and version to what the module could release now; version stays empty,
# and the reason is printed, when that is nothing. Never call it in a condition: that turns errexit
# off, and an API error would read as "nothing to release".
candidate() {
  local m="$1" last at
  version=""
  sha=""
  why="it failed $MAX_FAILURES times in a row"
  ! held "${m#rules_}" "$m" || return 0
  last="$(newest_tag "$m")"
  at="$(tag_date "$m-v$last")"
  if [ "$(days_since "$at")" -le 0 ]; then
    say "$m: v$last was tagged today, one release a day"
    return 0
  fi
  # A release takes up to 7 hours and may cross midnight; one that a person started is not in
  # this workflow's concurrency group.
  if [ $((now - at)) -lt 28800 ] && ! grep -Fqx "$m-v$last" "$tmp/published"; then
    say "$m: the release of v$last may still run"
    return 0
  fi
  why="no commit since v$last passed CI and Full with their nightlies"
  proven "$m" "$last" >"$tmp/proven"
  sha="$(head -n 1 "$tmp/proven")"
  if [ -z "$sha" ]; then
    say "$m: $why"
    return 0
  fi
  why="no commit that has them passed CI and Full with their nightlies"
  version="$(next_version "$m" "$sha")"
  [ -n "$version" ] || say "$m: no unreleased Changelog entry up to ${sha:0:9}"
}

dart="$(released rules_dart | newest)"
flutter="$(released rules_flutter | newest)"
[ -n "$dart" ] && [ -n "$flutter" ] || { echo "auto_release: a module has no published release" >&2; exit 1; }
trusted=true
for m in rules_dart rules_flutter; do
  genuine "$m-v$(released "$m" | newest)" || trusted=false
  last="$(newest_tag "$m")"
  if ! git -C "$repo" merge-base --is-ancestor "refs/tags/$m-v$last^{commit}" refs/remotes/origin/main; then
    needs_person "the newest tag $m-v$last is not on main: tag a higher version with the tag workflow, or delete it while the tag ruleset is off (RELEASING.md, \"Stop or undo\")"
    trusted=false
  fi
done
if [ "$trusted" = false ]; then
  say "nothing is done until a person has looked at that"
  for name in module version sha floor examples dart_tag flutter_tag; do output "$name" ""; done
  output attention "$attention"
  exit 0
fi
dart_at="$(tag_date "rules_dart-v$dart")"
flutter_at="$(tag_date "rules_flutter-v$flutter")"
dart_age="$(days_since "$dart_at")"
flutter_age="$(days_since "$flutter_at")"
flutter_floor="$(floor_at "refs/tags/rules_flutter-v$flutter")"
main_floor="$(floor_at refs/remotes/origin/main)"
# rules_flutter's turn: no release of it has the floor of the newest rules_dart yet.
order=(rules_dart rules_flutter)
! newer "$dart" "$flutter_floor" || order=(rules_flutter rules_dart)

# overdue <module> <why>: tells a person when changes of the module wait for too long.
overdue() {
  local old last entry
  last="$(newest_tag "$1")"
  [ "$(days_since "$(tag_date "$1-v$last")")" -gt 0 ] || return 0
  old="$(git -C "$repo" rev-list --first-parent --max-count=1 --before="$((now - OVERDUE_DAYS * 86400))" refs/remotes/origin/main "^refs/tags/$1-v$last")"
  [ -n "$old" ] || return 0
  entry="$(next_version "$1" "$old")"
  [ -z "$entry" ] || needs_person "$1 has changes that are on main for more than $OVERDUE_DAYS days without a release: $2"
}

module=""
for m in "${order[@]}"; do
  if [ "${order[0]}" = rules_flutter ] && [ "$m" = rules_dart ] && [ "$dart_age" -lt "$WAIT_DAYS" ]; then
    say "rules_dart: waits for a rules_flutter release with the floor $dart (day $dart_age of $WAIT_DAYS)"
    overdue "$m" "it waits for rules_flutter"
    continue
  fi
  candidate "$m"
  if [ -z "$version" ]; then
    overdue "$m" "$why"
    continue
  fi
  if [ "$m" = rules_flutter ]; then
    floor="$(floor_at "$sha")"
    if [ "$floor" != "$dart" ]; then
      say "rules_flutter: the newest proven commit ${sha:0:9} has the floor $floor, not $dart"
      overdue "$m" "no commit with the floor $dart passed CI and Full with their nightlies"
      continue
    fi
    if [ "${order[0]}" = rules_dart ] && [ "$flutter_age" -lt "$WAIT_DAYS" ]; then
      unreleased="$(next_version rules_dart "$sha")"
      if [ -n "$unreleased" ]; then
        say "rules_flutter: an unreleased change of rules_dart goes first (day $flutter_age of $WAIT_DAYS)"
        overdue "$m" "it waits for rules_dart"
        continue
      fi
    fi
  fi
  module="$m"
  say "$m: release $version from $sha"
  break
done
[ -n "$module" ] || { version="" sha=""; }

floor=""
if newer "$dart" "$main_floor" && ! held floor "floor of rules_flutter"; then
  floor="$dart"
  say "floor: main still needs $dart"
fi

# The registry. The versions come from the registry's repository: asking bcr.bazel.build for a
# version that is not there yet would make its cache answer 404 for an hour.
on_registry() { # on_registry <module>: the merged versions
  local name="ai_$1" rc=0
  gh api "repos/$REGISTRY/contents/modules/$name/metadata.json" -H "Accept: application/vnd.github.raw" \
    >"$tmp/metadata" 2>"$tmp/error" || rc=$?
  if [ "$rc" -eq 0 ]; then
    jq -r '.versions[]' "$tmp/metadata"
  elif ! grep -q "HTTP 404" "$tmp/error"; then
    cat "$tmp/error" >&2
    return 1
  fi
}
serves() { # serves <module> <version>: the registry has merged that version and serves it
  grep -Fqx "$2" "$tmp/on_registry.$1" &&
    curl -fsS -o /dev/null "$BCR_URL/modules/ai_$1/$2/source.json"
}
registry_tag() { # registry_tag <module>: prints the tag to publish, or nothing
  local m="$1" v="" pull latest
  # One open pull request per module at most: theirs is a repository of volunteers.
  pull="$(jq -r --arg m "$m" '[.[] | select(.state == "OPEN" and (.headRefName | test("-" + $m + "-v[0-9.]+$")))][0] // empty
    | .url + (if .isDraft then " is a draft: read it and mark it ready, which is your approval" else " waits for the registry" end)' "$tmp/pulls")"
  if [ -n "$pull" ]; then
    echo "registry: $m: $pull" >>"$tmp/waits"
    return 0
  fi
  if [ "$m" = rules_dart ]; then
    v="$dart"
  else
    # The newest release whose rules_dart the registry serves. rules_dart may be ahead of it.
    for v in $(released rules_flutter | sort -Vr | head -n 20) ""; do
      [ -z "$v" ] || ! serves rules_dart "$(floor_at "refs/tags/rules_flutter-v$v")" || break
    done
    [ -n "$v" ] || { say "registry: rules_flutter: waits until the registry serves the rules_dart of its floor"; return 0; }
  fi
  latest="$(newest <"$tmp/on_registry.$m")"
  # Its newest pull request: merged, merged for more than a day, or closed; empty when there is none.
  pull="$(jq -r --arg h "-$m-v$v" --argjson now "$now" '[.[] | select(.headRefName | endswith($h))][0] // empty
    | if .state != "MERGED" then "closed \(.url)"
      elif $now - (.mergedAt | fromdateiso8601) > 86400 then "late \(.url)" else "merged \(.url)" end' "$tmp/pulls")"
  if [ -n "$latest" ] && ! newer "$v" "$latest"; then
    say "registry: $m: has $latest"
    if [ "${pull%% *}" = late ] && ! serves "$m" "$v"; then
      needs_person "registry: $m: ${pull#* } is merged for more than a day, but the registry does not serve $v"
    fi
    return 0
  fi
  case "$pull" in
    "") ;;
    closed*)
      needs_person "registry: $m: ${pull#* } was closed without a merge, so $v stays off the registry: reopen it, or publish the next version"
      return 0
      ;;
    late*)
      needs_person "registry: $m: ${pull#* } is merged for more than a day, but the registry does not list $v"
      return 0
      ;;
    *)
      say "registry: $m: the pull request of $v is merged, not listed yet"
      return 0
      ;;
  esac
  genuine "$m-v$v" || return 0
  ! held "registry-${m#rules_}" "registry: $m" || return 0
  say "registry: $m: publish $v"
  echo "$m-v$v"
}
dart_tag=""
flutter_tag=""
if [ "${BCR_PUBLISH_ENABLED:-}" = true ]; then
  on_registry rules_dart >"$tmp/on_registry.rules_dart"
  on_registry rules_flutter >"$tmp/on_registry.rules_flutter"
  gh pr list --repo "$REGISTRY" --author "$FORK_OWNER" --state all --limit 100 --json state,url,isDraft,headRefName,mergedAt >"$tmp/pulls"
  : >"$tmp/waits"
  # Through a file: errexit does not reach into "$(...)".
  registry_tag rules_dart >"$tmp/dart_tag"
  registry_tag rules_flutter >"$tmp/flutter_tag"
  dart_tag="$(cat "$tmp/dart_tag")"
  flutter_tag="$(cat "$tmp/flutter_tag")"
  while read -r line; do needs_person "$line"; done <"$tmp/waits"
else
  say "registry: off (BCR_PUBLISH_ENABLED is not true)"
fi

# The examples follow the newest release of each module: rules_dart through
# the floor commit, rules_flutter through the examples pull request. A base
# without examples has nothing to move.
examples=""
if git -C "$repo" show refs/remotes/origin/main:examples/flutter_app/MODULE.bazel >"$tmp/example_module" 2>/dev/null; then
  current="$(sed -n 's/^bazel_dep(name = "ai_rules_flutter", version = "\([^"]*\)".*/\1/p' "$tmp/example_module" | head -n 1)"
  if [ -n "$current" ] && newer "$flutter" "$current" && ! held examples "examples of rules_flutter"; then
    examples="$flutter"
  fi
fi

output module "$module"
output version "$version"
output sha "$sha"
output floor "$floor"
output examples "$examples"
output dart_tag "$dart_tag"
output flutter_tag "$flutter_tag"
output attention "$attention"
