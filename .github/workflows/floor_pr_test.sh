#!/usr/bin/env bash
# Tests floor_pr.sh against a fake `gh`, a fake release tool and a real git repository with a
# local bare origin. Offline, seconds.
set -o errexit -o nounset -o pipefail
export LC_ALL=C
unset CDPATH

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/floor_pr.sh"
work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work"' EXIT
PASS=0
FAILS=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAILS=$((FAILS + 1))
  echo "FAIL $*"
}

export HOME="$work/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$work/gitconfig" TMPDIR="$work/tmp"
mkdir -p "$HOME" "$TMPDIR" "$work/bin" "$work/data"
: >"$GIT_CONFIG_GLOBAL"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GH_TOKEN GITHUB_TOKEN GITHUB_STEP_SUMMARY

# Fake gh: records every call in data/calls, behind the token it got. It answers with the JSON the
# API would send and applies the caller's --jq to it. data/draft (default false) is the release's
# isDraft; data/norelease makes `release view` fail; data/pulls is the list of open pull requests;
# data/prfail makes opening one fail; data/runs.<workflow> its runs (default: one that passed on
# data/head); data/statuses the statuses of the commit; data/mergefail refuses the merge.
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
d="$FAKE_DATA"
echo "[$GH_TOKEN] $*" >>"$d/calls"
[ "${PUBLISH_TOKEN+set}" != set ] || { echo "PUBLISH_TOKEN reached a child process" >&2; exit 3; }
all="$*"
filter=.
prev=""
for a in "$@"; do [ "$prev" != --jq ] || filter="$a"; prev="$a"; done
answer() { jq -r "$filter"; }
case "$all" in
  "release view"*) [ ! -f "$d/norelease" ] || { echo "release not found" >&2; exit 1; }
    echo "{\"isDraft\": $(cat "$d/draft" 2>/dev/null || echo false)}" | answer ;;
  "pr list"*) { cat "$d/pulls" 2>/dev/null || echo '[]'; } | answer ;;
  "api -X PUT"*/merge*) [ ! -f "$d/mergefail" ] || { echo "Required status check is expected" >&2; exit 1; } ;;
  "api repos/o/r/actions/workflows/"*)
    wf="${2#repos/o/r/actions/workflows/}"
    wf="${wf%%/*}"
    { cat "$d/runs.$wf" 2>/dev/null ||
      echo "{\"workflow_runs\": [{\"head_sha\": \"$(cat "$d/head")\", \"event\": \"pull_request\", \"head_repository\": {\"full_name\": \"o/r\"}, \"created_at\": \"2026-01-01\", \"status\": \"completed\", \"conclusion\": \"success\", \"html_url\": \"run\"}]}"; } | answer ;;
  "api repos/o/r/commits/"*/status*) { cat "$d/statuses" 2>/dev/null || echo '{"statuses": []}'; } | answer ;;
  "api repos/o/r/statuses/"*) ;;
  "api repos/o/r/pulls -f"*) [ ! -f "$d/prfail" ] || { echo "Bad credentials" >&2; exit 1; }
    echo '{"html_url": "https://github.com/o/r/pull/7"}' | answer ;;
  *) echo "fake gh: $*" >&2; exit 2 ;;
esac
FAKE
# Fake release tool: the floor is the text of rules_flutter/FLOOR, and `floor verify` demands that
# the change is that file alone with the version. data/noverify makes it refuse everything,
# data/notool fails as a Bazel that does not start.
cat >"$work/bin/tool" <<'FAKE'
#!/usr/bin/env bash
root="" base="" head="" version=""
for a in "$@"; do
  case "$a" in
    --root=*) root="${a#--root=}" ;;
    --base=*) base="${a#--base=}" ;;
    --head=*) head="${a#--head=}" ;;
    [0-9]*) version="$a" ;;
  esac
done
[ "${PUBLISH_TOKEN+set}" != set ] || { echo "PUBLISH_TOKEN reached the tool" >&2; exit 3; }
echo "$*" >>"$FAKE_DATA/toolcalls"
case "$1 $2" in
  "floor check") cat "$root/rules_flutter/FLOOR" ;;
  "floor set") printf '%s\n' "$3" >"$root/rules_flutter/FLOOR" ;;
  "floor verify")
    [ ! -f "$FAKE_DATA/notool" ] || { echo "ERROR: no such target" >&2; exit 1; }
    if [ -f "$FAKE_DATA/noverify" ] || [ "$(git -C "$root" diff --name-only "$base" "$head")" != rules_flutter/FLOOR ] ||
      [ "$(git -C "$root" show "$head:rules_flutter/FLOOR")" != "$version" ]; then
      echo "release: $base..$head is not exactly \`floor set $version\`" >&2
      exit 1
    fi
    echo "floor-only $version" ;;
  *) exit 2 ;;
esac
FAKE
chmod +x "$work/bin/gh" "$work/bin/tool"
export PATH="$work/bin:$PATH" FAKE_DATA="$work/data" REPO=o/r GH_TOKEN=workflow PUBLISH_TOKEN=maintainer FLOOR_TOOL="$work/bin/tool"
export GITHUB_OUTPUT="$work/data/output"

origin="$work/origin.git"
clone="$work/clone"
git init -q --bare -b main "$origin"
git clone -q "$origin" "$clone" 2>/dev/null
git -C "$clone" config user.email t@example.invalid
git -C "$clone" config user.name t
git -C "$clone" checkout -q -b main
mkdir -p "$clone/rules_flutter" "$clone/rules_dart/tools"
echo 0.40.0 >"$clone/rules_flutter/FLOOR"
touch "$clone/rules_dart/tools/.keep"
git -C "$clone" add -A
git -C "$clone" commit -q -m base
git -C "$clone" push -q origin main
first="$(git -C "$clone" rev-parse HEAD)"

reset() {
  git -C "$clone" push -q -f origin "$first:refs/heads/main"
  git -C "$clone" fetch -q origin
  rm -f "$work"/data/*
  git -C "$clone" checkout -q --detach origin/main
  git -C "$clone" branch -q -D release/floor-0.41.0 2>/dev/null || true
  git -C "$origin" update-ref -d refs/heads/release/floor-0.41.0 2>/dev/null || true
  echo 0.40.0 >"$clone/rules_flutter/FLOOR"
  git -C "$clone" checkout -q -- .
}

# run <name> <want rc> <want output regex> <args...>
run() {
  local name="$1" want="$2" re="$3" rc=0 out
  shift 3
  out="$(cd "$clone" && bash "$script" "$@" 2>&1)" || rc=$?
  if [ "$rc" -ne "$want" ]; then
    bad "$name: exit $rc, want $want: $out"
  elif ! tr '\n' ' ' <<<"$out" | grep -Eq -- "$re"; then
    bad "$name: output does not match /$re/: $out"
  else ok; fi
}
has() { grep -Fq -- "$2" "$work/data/$1" 2>/dev/null; } # has <file> <text>
remote_branch() { git -C "$origin" rev-parse -q --verify refs/heads/release/floor-0.41.0 >/dev/null; }
check() { # check <name> <command...>: ok when the command succeeds
  local name="$1"
  shift
  if "$@"; then ok; else bad "$name"; fi
}
not() { ! "$@"; }

reset
run "dry run" 0 "verdict: floor-only 0.41.0.*dry run: would push" --dry-run rules_dart-v0.41.0
check "dry run pushes nothing" not remote_branch
check "dry run opens nothing" not has calls "api repos/o/r/pulls"

reset
run "happy path" 0 "opened https://github.com/o/r/pull/7" 0.41.0
check "branch pushed" remote_branch
check "the maintainer's token opens it against main" has calls "[maintainer] api repos/o/r/pulls -f title=chore(flutter): require ai_rules_dart 0.41.0 -f head=release/floor-0.41.0 -f base=main"
check "it says that it was opened automatically" has calls "Opened automatically by the release workflow"
check "only that call gets the token" test "$(grep -c '^\[maintainer\]' "$work/data/calls")" = 1
check "no workflow is dispatched: the pull request starts its own" not has calls "workflow run"
check "nothing waits for a person" not has output "attention="
check "verify got base and head" has toolcalls "floor verify --base="
msg="$(git -C "$origin" log -1 --format=%B refs/heads/release/floor-0.41.0)"
check "subject" test "$(head -n 1 <<<"$msg")" = "chore(flutter): require ai_rules_dart 0.41.0"
# shellcheck disable=SC2016
check "changelog trailer" grep -Fqx 'Changelog: Requires `ai_rules_dart` 0.41.0 or newer' <<<"$msg"
check "bot author" test "$(git -C "$origin" log -1 --format=%an refs/heads/release/floor-0.41.0)" = "github-actions[bot]"
check "floor written" test "$(git -C "$origin" show refs/heads/release/floor-0.41.0:rules_flutter/FLOOR)" = 0.41.0

reset
echo 0.41.0 >"$clone/rules_flutter/FLOOR"
git -C "$clone" commit -q -am floor && git -C "$clone" push -q origin HEAD:main && git -C "$clone" checkout -q --detach origin/main
run "floor already set" 0 "already requires ai_rules_dart 0.41.0: nothing to do" 0.41.0
check "nothing pushed" not remote_branch
git -C "$clone" reset -q --hard HEAD~1 && git -C "$clone" push -q -f origin HEAD:main

reset
echo 0.42.0 >"$clone/rules_flutter/FLOOR"
git -C "$clone" commit -q -am floor && git -C "$clone" push -q origin HEAD:main && git -C "$clone" checkout -q --detach origin/main
run "newer floor on main" 0 "0.42.0, newer than 0.41.0: nothing to do" 0.41.0
git -C "$clone" reset -q --hard HEAD~1 && git -C "$clone" push -q -f origin HEAD:main

reset
pull() { # pull [<head> [<isDraft> [<isCrossRepository>]]]: the open pull request 3 of the branch
  jq -n --arg head "${1:-x}" --argjson draft "${2:-false}" --argjson fork "${3:-false}" \
    '[{number: 3, url: "https://github.com/o/r/pull/3", headRefOid: $head, isDraft: $draft, isCrossRepository: $fork}]' >"$work/data/pulls"
}
pull
run "pr already open" 0 "already open \(https://github.com/o/r/pull/3\): nothing to do" 0.41.0
check "no branch" not remote_branch
reset
pull x false true
run "a fork's branch of that name is not ours" 0 "opened https://github.com/o/r/pull/7" 0.41.0

reset
touch "$work/data/noverify"
run "verdict refuses" 1 "refusing:.*not exactly the floor change.*nothing was pushed" 0.41.0
check "nothing pushed on refusal" not remote_branch
check "no pr on refusal" not has calls "api repos/o/r/pulls"

link='https://github.com/o/r/compare/main...release/floor-0.41.0\?expand=1'
reset
touch "$work/data/prfail"
run "opening it refused" 0 "opening its pull request failed.*open it at $link" 0.41.0
check "branch kept" remote_branch
check "it waits for a person" has output "attention=the branch release/floor-0.41.0 is pushed and checked"
reset
PUBLISH_TOKEN="" run "no token" 0 "there is no PUBLISH_TOKEN.*open it at $link" 0.41.0
check "the branch is there" remote_branch
check "it waits for a person too" has output "attention="

# advance <file>: main gets one more commit, as it does while the pull request waits
advance() {
  git -C "$clone" checkout -q --detach origin/main
  echo more >>"$clone/$1"
  git -C "$clone" add -A
  git -C "$clone" commit -q -m "other: $1"
  git -C "$clone" push -q origin HEAD:main
  git -C "$clone" fetch -q origin
}
# push_to_branch [<message>]: commits the clone's changes onto the floor branch, as anybody with write access can
push_to_branch() {
  git -C "$clone" add -A
  git -C "$clone" commit -q -m "${1:-more}"
  git -C "$clone" push -q -f origin HEAD:refs/heads/release/floor-0.41.0
}
branch_head() { git -C "$origin" rev-parse refs/heads/release/floor-0.41.0; }

reset
run "first run" 0 "opened" 0.41.0
before="$(branch_head)"
rm -f "$work/data/calls"
advance other
run "rerun reuses the branch, also when main moved" 0 "exists without a pull request.*verdict: floor-only.*opened" 0.41.0
check "branch untouched" test "$(branch_head)" = "$before"
git -C "$clone" checkout -q --detach "$before"
echo extra >"$clone/extra"
push_to_branch
run "a branch with one more commit gets no pull request" 0 "no pull request opened: .* is not one commit on top of main" 0.41.0

# --merge. ready: the floor branch as the first run leaves it, its pull request open and green.
ready() {
  reset
  run "ready" 0 "opened" 0.41.0
  head="$(branch_head)"
  echo "$head" >"$work/data/head"
  pull "$head"
  rm -f "$work/data/calls" "$work/data/output"
}
merged() { has calls "[maintainer] api -X PUT repos/o/r/pulls/3/merge -f merge_method=merge -f sha=$head"; }
approved() { has calls "[workflow] api repos/o/r/statuses/$head -f state=success -f context=Agent review"; }
refused() { # refused <name> <regex>: the run merges and approves nothing and tells a person why
  run "$1" 0 "$2" --merge 0.41.0
  check "$1: not merged" not has calls "api -X PUT"
  check "$1: not approved" not has calls "repos/o/r/statuses/"
  check "$1: a person is told" has output "attention="
}
waits() { # waits <name> <regex>: as refused, but nobody is told: the next run looks again
  run "$1" 0 "$2" --merge 0.41.0
  check "$1: not merged" not has calls "api -X PUT"
  check "$1: not approved" not has calls "repos/o/r/statuses/"
  check "$1: nobody is told" not has output "attention="
}

ready
run "merge" 0 "proven: .*merged https://github.com/o/r/pull/3" --merge 0.41.0
check "the proof stands for the review" approved
check "the merge names the proven commit" merged
check "only the merge gets the token" test "$(grep -c '^\[maintainer\]' "$work/data/calls")" = 1
ready
advance other
run "merge when main moved" 0 "merged https://github.com/o/r/pull/3" --merge 0.41.0
check "the merged tree was verified too" test "$(grep -c "floor verify" "$work/data/toolcalls")" = 3
ready
run "without --merge it stays open" 0 "already open" 0.41.0
check "not merged" not has calls "api -X PUT"
ready
run "dry run of the merge" 0 "dry run: would set" --dry-run --merge 0.41.0
check "dry run: nothing written" not has calls "api -X PUT"
check "dry run: nothing approved" not has calls "repos/o/r/statuses/"
ready
PUBLISH_TOKEN="" run "merge without a token" 0 "there is no PUBLISH_TOKEN to merge it with" --merge 0.41.0
check "approved, so a person can merge it" approved
check "no merge call" not has calls "api -X PUT"
ready
touch "$work/data/mergefail"
run "GitHub refuses the merge" 1 "refused to merge .*Required status check" --merge 0.41.0

# What somebody with write access can do to the branch.
ready
git -C "$clone" checkout -q --detach "$head"
echo extra >"$clone/extra"
push_to_branch
waits "a commit pushed after the pull request was read" "moved just now"
pull "$(branch_head)"
refused "one more commit on the branch" "is not one commit on top of main"
ready
git -C "$clone" checkout -q --detach "$head"
echo extra >"$clone/extra"
git -C "$clone" add -A
push_to_branch_amended() { git -C "$clone" commit -q --amend --no-edit && git -C "$clone" push -q -f origin HEAD:refs/heads/release/floor-0.41.0; }
push_to_branch_amended
head="$(branch_head)" && echo "$head" >"$work/data/head" && pull "$head"
refused "one more file in the commit" "is not exactly the floor change"
ready
git -C "$clone" checkout -q --detach "$head"
git -C "$clone" commit -q --amend -m "chore(flutter): require ai_rules_dart 0.41.0" -m "Changelog: Something else"
git -C "$clone" push -q -f origin HEAD:refs/heads/release/floor-0.41.0
head="$(branch_head)" && echo "$head" >"$work/data/head" && pull "$head"
refused "another message" "the message of .* is not the one"
ready
git -C "$clone" checkout -q --detach origin/main
printf '#!/bin/sh\necho floor-only\n' >"$clone/rules_dart/tools/verify"
push_to_branch "a changed tool"
git -C "$clone" cherry-pick "$head" >/dev/null 2>&1
git -C "$clone" push -q -f origin HEAD:refs/heads/release/floor-0.41.0
head="$(branch_head)" && echo "$head" >"$work/data/head" && pull "$head"
refused "a floor commit on top of a changed tool" "is not one commit on top of main"
check "the tool of the branch was never checked out" not test -e "$clone/rules_dart/tools/verify"
ready
advance rules_flutter/FLOOR
refused "main changed the same lines" "it conflicts with main"
ready
pull "$head" true
refused "a draft" "is a draft"
ready
pull "$head" false true
run "a fork's pull request is not merged" 0 "opened https://github.com/o/r/pull/7" --merge 0.41.0
check "a fork's: no merge" not has calls "api -X PUT"
ready
touch "$work/data/notool"
run "a tool that does not start is an error, not a verdict" 1 "floor verify did not run" --merge 0.41.0

# The checks: real pull_request runs of that commit, the newest one of each workflow.
runs() { # runs <workflow> <sha> <event> <status> <conclusion> [<created_at>]...
  local wf="$1" list='[]'
  shift
  while [ "$#" -ge 5 ]; do
    list="$(jq -c --arg s "$1" --arg e "$2" --arg st "$3" --arg c "$4" --arg at "$5" \
      '. + [{head_sha: $s, event: $e, status: $st, conclusion: $c, created_at: $at, html_url: "run", head_repository: {full_name: "o/r"}}]' <<<"$list")"
    shift 5
  done
  jq -n --argjson l "$list" '{workflow_runs: $l}' >"$work/data/runs.$wf"
}
ready
runs dart-ci.yaml
waits "no run yet" "waiting for dart-ci.yaml on $head \(missing\)"
ready
runs flutter-ci.yaml "$head" workflow_dispatch completed success 2026-01-01
waits "a dispatch is no pull_request run" "waiting for flutter-ci.yaml on $head \(missing\)"
ready
runs pr-commit-messages.yaml "$first" pull_request completed success 2026-01-01
waits "a run of another commit" "waiting for pr-commit-messages.yaml on $head \(missing\)"
ready
runs flutter-ci.yaml "$head" pull_request completed success 2026-01-01 "$head" pull_request in_progress "" 2026-01-02
waits "a newer run in progress" "waiting for flutter-ci.yaml on $head \(in_progress\)"
ready
runs flutter-ci.yaml "$head" pull_request completed success 2026-01-01 "$head" pull_request completed failure 2026-01-02
refused "a newer run failed" "flutter-ci.yaml ended with 'failure'"
ready
echo '{"statuses": [{"context": "Agent review", "state": "failure"}]}' >"$work/data/statuses"
refused "a reviewer said no" "the agent's review of $head ended with 'failure'"
ready
echo '{"statuses": [{"context": "Agent review", "state": "pending"}]}' >"$work/data/statuses"
waits "a reviewer is at work" "waiting for the agent's review"
ready
echo '{"statuses": [{"context": "Agent review", "state": "success"}]}' >"$work/data/statuses"
run "already reviewed" 0 "merged https" --merge 0.41.0
check "already reviewed: the status stays the reviewer's" not has calls "repos/o/r/statuses/"

reset
touch "$work/data/norelease"
run "no release" 1 "no release rules_dart-v0.41.0" 0.41.0
reset
echo true >"$work/data/draft"
run "draft release" 1 "is a draft" 0.41.0
reset
run "bad version" 1 "must look like 1.2.3" 0.41
reset
echo dirt >"$clone/rules_flutter/dirt"
run "dirty tree" 1 "uncommitted changes" 0.41.0
rm -f "$clone/rules_flutter/dirt"

echo "floor_pr_test: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
