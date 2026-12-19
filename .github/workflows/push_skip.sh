#!/usr/bin/env bash
# The `changes` job of dart-ci.yaml and flutter-ci.yaml, on a push to main or a merge group of the
# merge queue: may this module's jobs be skipped because the commit is already proven? A merge group
# takes rules 1 to 3 as a push does (rule 0 is about a push after the queue).
#
# Writes to $GITHUB_OUTPUT: `skip=true|false`; `proof-of=<sha>` (rule 1) or `proof-run=<url>`
# (rules 2 and 3) when it skips; `inert-since-green=true|false` (rule 1 alone: a same-tree match proves
# nothing for a job no pull request runs, e.g. the Dart `flake-sweep`, and saves none of the disk
# caches that only main's Flutter legs write); and, with PUSH_SKIP_LINT=1,
# `lint=` and `ops=` (the other answers of dart-ci's `changes` job). Every skip writes its proof to
# $GITHUB_STEP_SUMMARY. Never exits non-zero for "run": every doubt (shallow checkout, API failure,
# classifier error, no proof within the bound) says so on stderr and answers `skip=false`.
# Only a usage error fails the step.
#
# Five proofs, each is enough; anything else runs everything:
#   G. THE GROUP AHEAD (a merge group only). The pull request's own diff, from the group's base to this
#      commit, is inert for the module: the group ahead (or main), which merges first, proves the rest.
#      Writes `group-ahead=<base>` and `proof-of=<base>`, and `inert-since-green=true`.
#   0. THE MERGE GROUP OF THIS COMMIT (a push only). A successful `merge_group` run of this workflow
#      on a gh-readonly-queue/main/ branch whose head is this very commit: the merge queue (method
#      MERGE) moves main to the commit it tested. Writes `merge-group=true` and `proof-run=<url>`:
#      the main-only jobs ran there, so they skip here too.
#   1. INERT SINCE GREEN. Walk main's first-parent history (at most PUSH_SKIP_ANCESTORS, default 50)
#      from the newest ancestor S0 whose push run of this workflow passed the module's PROOF_JOB for
#      real (a run that skipped its jobs is not a proof, so a chain of skips never drifts). The WHOLE
#      diff S0..HEAD is classified by `.github/ci_scope.sh` as it is AT S0, which the pushed commits
#      cannot have edited. The walk stops at the first relevant diff.
#   2. SAME TREE AS A PASSED PULL REQUEST RUN. A successful `pull_request` run of this workflow
#      from a branch of this repository (a fork could record any tree)
#      whose PROOF_JOB passed, and whose `changes` job recorded (in the name of its `tested-tree`
#      step) the tree hash of the merge commit it checked out, equal to this commit's tree. Trees
#      only: never a branch or a commit name. Two pull requests merged in turn make a tree no run
#      tested, so it runs.
#   3. INERT SINCE A TESTED TREE. Rule 2's run, of the pull request that this commit or one of its
#      ancestors merged (an ancestor whose whole diff to HEAD is inert, at most
#      PUSH_SKIP_PR_ANCESTORS, default 10), whose tested tree differs from this commit's in files
#      that are inert for the module only. So a merge of agent notes between a pull request's run
#      and its merge costs no second run, and a commit that rule 2 skipped does not end the chain.
#      The proof is always a run that did the work, and the WHOLE difference of the two trees is
#      classified, so a chain of skips never drifts. The classifier is the one of the tested tree:
#      a tree with another copy is no proof.
# CACHE KEYS: a diff that changes a file hashed into the module's cache keys (PUSH_SKIP_CACHE_KEYS,
# one `case` pattern per line) never skips: main alone saves those caches. Rule 2 checks the
# commit's own diff (HEAD^1..HEAD), rule 3 that of every commit since the proven one too.
#
# Env: MODULE (dart|flutter), WORKFLOW (e.g. dart-ci.yaml), PROOF_JOB (name prefix of the module's
#      job whose success means it ran), EVENT, SHA, REPO, GH_TOKEN. Optional: PUSH_SKIP_CACHE_KEYS,
#      PUSH_SKIP_ANCESTORS, PUSH_SKIP_PR_RUNS (pull request runs to read, default 30),
#      PUSH_SKIP_PR_ANCESTORS, PUSH_SKIP_LINT=1 with OPS_RE (the ops pattern), PUSH_SKIP_GROUP_BASE (a merge
#      group's merge_group.base_sha, rule G).
set -o errexit -o nounset -o pipefail

: "${MODULE:?push_skip: MODULE is required}"
: "${WORKFLOW:?push_skip: WORKFLOW is required}"
: "${PROOF_JOB:?push_skip: PROOF_JOB is required}"
: "${EVENT:?push_skip: EVENT is required}"
: "${SHA:?push_skip: SHA is required}"
: "${REPO:?push_skip: REPO is required}"
lint_mode="${PUSH_SKIP_LINT:-}"
cache_keys="${PUSH_SKIP_CACHE_KEYS:-}"
[ -z "$lint_mode" ] || : "${OPS_RE:?push_skip: OPS_RE is required with PUSH_SKIP_LINT}"
max="${PUSH_SKIP_ANCESTORS:-50}"
pr_runs="${PUSH_SKIP_PR_RUNS:-30}"
pr_ancestors="${PUSH_SKIP_PR_ANCESTORS:-10}"
server="${GITHUB_SERVER_URL:-https://github.com}"

emit() {
  echo "$1=$2"
  if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$1=$2" >>"$GITHUB_OUTPUT"; fi
}
summary() {
  echo "push_skip: $1"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then echo "$1" >>"$GITHUB_STEP_SUMMARY"; fi
}
run_all() { # run_all <why> [inert-since-green]
  summary "$MODULE jobs run: $1"
  emit skip false
  emit inert-since-green false
  if [ -n "$lint_mode" ]; then
    emit lint true
    emit ops true
  fi
  exit 0
}
doubt() { run_all "$1"; }

case "$EVENT" in
  push | merge_group) ;;
  *) run_all "a $EVENT run always runs everything" ;;
esac
git rev-parse --git-dir >/dev/null 2>&1 || run_all "no git checkout (the changes job needs fetch-depth: 0)"
[ "$(git rev-parse --is-shallow-repository)" = false ] || run_all "the checkout is shallow (the changes job needs fetch-depth: 0)"

# proof_job_passed <run id>: the run's PROOF_JOB jobs exist and all succeeded (rc 2: API failure).
proof_job_passed() {
  local jobs
  jobs="$(gh run view "$1" --repo "$REPO" --json jobs)" || return 2
  jq -e --arg p "$PROOF_JOB" '[.jobs[] | select(.name | startswith($p))] | length > 0 and all(.conclusion == "success")' <<<"$jobs" >/dev/null
}

# runs_of <event> <extra gh args...>: ids of successful runs of the workflow, newest first.
# Push runs must be on main; a partial dispatch never reaches here (the events differ).
list_runs() {
  local event="$1"
  shift
  gh run list --repo "$REPO" --workflow "$WORKFLOW" --event "$event" --status success "$@" \
    --json databaseId,headBranch,conclusion \
    --jq '.[] | select(.conclusion == "success" and (if "'"$event"'" == "push" then .headBranch == "main" else true end)) | .databaseId'
}

# passing_push_run <commit>: id of a push run on main at <commit> whose PROOF_JOB passed.
passing_push_run() {
  local ids id rc
  ids="$(list_runs push --commit "$1" --limit 20)" || return 2
  for id in $ids; do
    rc=0
    proof_job_passed "$id" || rc=$?
    if [ "$rc" -eq 0 ]; then echo "$id"; return 0; fi
    if [ "$rc" -eq 2 ]; then return 2; fi
  done
}

# tested_tree <jobs json>: the tree the run's `changes` job recorded, or nothing.
# Any job: only a `changes` job has the step, and the two workflows name that job differently.
tested_tree() {
  jq -r '[.jobs[] | .steps[]? | select((.name | startswith("tested-tree ")) and .conclusion == "success") | .name | ltrimstr("tested-tree ")] | first // empty' <<<"$1"
}

# from_this_repo <run id>: A fork edits the workflow its own run uses, so it can record any tree:
# only this repository's branches are a proof (rc 2: API failure).
from_this_repo() {
  local from
  from="$(gh api "repos/$REPO/actions/runs/$1" --jq '.head_repository.full_name')" || return 2
  [ "$from" = "$REPO" ] || { echo "push_skip: run $1 is from ${from:-an unknown repository}, not a proof"; return 1; }
}

# tree_diff <tree>: the paths that differ between <tree>, a tree of a merge commit that no branch
# holds any more, and $SHA. Git cannot read it without a fetch of that commit, the API can. A path
# git still quotes (a tab, a quote) never matches the API's, so it counts as different.
tree_diff() {
  local listing
  listing="$(gh api "repos/$REPO/git/trees/$1?recursive=1")" || return 2
  listing="$(jq -er 'if .truncated != false then error("truncated") else .tree[] | select(.type != "tree") | "\(.mode) \(.sha)\t\(.path)" end' <<<"$listing")" || return 2
  { printf '%s\n' "$listing"; git -c core.quotePath=false ls-tree -r --format='%(objectmode) %(objectname)%x09%(path)' "$SHA"; } |
    sort | uniq -u | cut -f 2- | sort -u
}

# touches_cache_key <paths>: first path matching a PUSH_SKIP_CACHE_KEYS pattern.
touches_cache_key() {
  local p pat
  [ -n "$cache_keys" ] || return 1
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    while IFS= read -r pat; do
      [ -n "$pat" ] || continue
      # shellcheck disable=SC2254
      case "$p" in $pat) echo "$p"; return 0 ;; esac
    done <<<"$cache_keys"
  done <<<"$1"
  return 1
}

# classify <scope script> <module> <paths>: the verdict on stdout, the exit code of ci_scope.sh.
classify() {
  printf '%s\n' "$3" | bash "$1" "$2"
}

# finish_skip inert|tree: lint and ops are answered for $files, the paths changed since the proof
finish_skip() {
  # `skip=true` is written last: a doubt below must leave `skip=false` as the only answer.
  local lint=false ops=false
  if [ -n "$lint_mode" ]; then
    if [ -n "$files" ]; then
      local rc=0
      classify "$scope" lint "$files" >/dev/null || rc=$?
      case "$rc" in 0) ;; 1) lint=true ;; *) doubt "ci_scope.sh lint failed (exit $rc)" ;; esac
      if printf '%s\n' "$files" | grep -Eq "$OPS_RE"; then ops=true; fi
    fi
    emit lint "$lint"
    emit ops "$ops"
  fi
  emit inert-since-green "$([ "$1" = inert ] && echo true || echo false)"
  [ -z "$group_ahead_of" ] || emit group-ahead "$group_ahead_of"
  emit skip true
  exit 0
}

head_tree="$(git rev-parse "$SHA^{tree}")" || doubt "cannot read the tree of $SHA"
scope="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/push_skip_ci_scope.$$.sh"
trap 'rm -f "$scope"' EXIT
files=""
group_ahead_of="" # rule G: the base of the group ahead that proves the module, written once the skip is final

# ---- Rule 0: the merge group of this very commit passed ----
# The merge queue (method MERGE) moves main to the commit its merge group tested. A push whose commit a
# successful merge_group run of this workflow tested needs nothing again: that run ran every job of a push
# but the Dart flake sweep, or the selection proved them. A run still going is waited for a while
# (PUSH_SKIP_QUEUE_WAIT seconds, default 300): main moves as soon as the required checks pass.
if [ "$EVENT" = push ]; then
  waited=0
  while :; do
    queued="$(gh run list --repo "$REPO" --workflow "$WORKFLOW" --event merge_group --commit "$SHA" --limit 5 \
      --json databaseId,headBranch,status,conclusion \
      --jq '.[] | select(.headBranch | startswith("gh-readonly-queue/main/")) | "\(.databaseId) \(.status) \(.conclusion)"')" \
      || doubt "listing the merge group runs of $SHA failed"
    proof0=""
    while read -r id status conclusion; do
      [ -n "$id" ] && [ "$status" = completed ] && [ "$conclusion" = success ] || continue
      rc=0
      from_this_repo "$id" || rc=$?
      [ "$rc" -ne 2 ] || doubt "reading merge group run $id failed"
      if [ "$rc" -eq 0 ]; then proof0="$id"; break; fi
    done <<<"$queued"
    if [ -n "$proof0" ]; then
      # Main alone saves the caches with these keys: a push that changes one runs (as in rule 2).
      before="${PUSH_SKIP_BEFORE:-}"
      git rev-parse -q --verify "${before:-x}^{commit}" >/dev/null 2>&1 || before="$SHA^1"
      own="$(git diff --no-renames --name-only "$before" "$SHA" 2>/dev/null)" || doubt "git diff of $SHA failed"
      if key="$(touches_cache_key "$own")"; then
        run_all "$key changed in this push and is hashed into a cache key (only main saves it)"
      fi
      summary "$MODULE jobs skipped, proof-of commit $SHA: merge group run $server/$REPO/actions/runs/$proof0 tested this exact commit and passed (the nightly still runs everything)"
      emit proof-run "$server/$REPO/actions/runs/$proof0"
      emit merge-group true
      finish_skip tree
    fi
    grep -q ' in_progress \| queued \| waiting \| pending \| requested ' <<<"$queued " || break
    [ "$waited" -lt "${PUSH_SKIP_QUEUE_WAIT:-300}" ] || break
    echo "push_skip: merge group run of $SHA still going; waiting"
    sleep 30
    waited=$((waited + 30))
  done
fi

# ---- Rule G: the group ahead (a merge group only) ----
# The merge queue builds each group on the group ahead of it (or on main) and merges the groups in order: a group
# merges only after the group ahead passed its own checks, and a group ahead that fails rebuilds every group behind
# it. So when the pull request's own diff, from the group's base (merge_group.base_sha, PUSH_SKIP_GROUP_BASE) to
# this commit, is inert for the module, the module's result here is its result on the base, which the group ahead
# (or main) proves. Exact as rule 1 is: the commit must be a merge onto the base, the classifier is the base's
# copy (an edit of it, or of a CI workflow, is never inert), the whole diff is classified, and a file hashed into a
# cache key runs everything. Pushes, pull requests and the nightly never read the variable.
# SAFE ONLY WHILE THE QUEUE'S GROUPING IS ALLGREEN (the `main` ruleset, merge_queue.grouping_strategy): every
# group's own required checks must pass before it merges, so the group ahead is proven before this one lands.
# Under HEADGREEN an inner group merges on the checks of the group behind it, and a module this rule skips
# there would land on main proven by nothing: switch this rule off before changing the grouping.
group_base="${PUSH_SKIP_GROUP_BASE:-}"
if [ "$EVENT" = merge_group ] && [ -n "$group_base" ]; then
  base_commit="$(git rev-parse -q --verify "$group_base^{commit}" 2>/dev/null)" || base_commit=""
  if [ -z "$base_commit" ]; then
    echo "push_skip: the group's base ${group_base:0:12} is not in the checkout: no proof by the group ahead"
  elif [ "$(git rev-parse -q --verify "$SHA^1" 2>/dev/null)" != "$base_commit" ]; then
    echo "push_skip: ${SHA:0:12} is not a merge onto the group's base ${group_base:0:12}: no proof by the group ahead"
  elif ! git show "$base_commit:.github/ci_scope.sh" >"$scope" 2>/dev/null; then
    echo "push_skip: the group's base ${group_base:0:12} has no .github/ci_scope.sh: no proof by the group ahead"
  else
    paths="$(git diff --no-renames --name-only "$base_commit" "$SHA")" || doubt "git diff ${group_base:0:12} $SHA failed"
    if key="$(touches_cache_key "$paths")"; then
      run_all "$key changed in this group's pull request and is hashed into a cache key (only main saves it)"
    fi
    rc=0
    if [ -n "$paths" ]; then classify "$scope" "$MODULE" "$paths" >/dev/null || rc=$?; fi
    case "$rc" in
      0)
        summary "$MODULE jobs skipped, proved by group ahead $base_commit: this pull request's own diff ($(grep -c . <<<"$paths" || true) files) is inert for $MODULE, and the queue merges this group only after the group ahead (or main) passed"
        emit proof-of "$base_commit"
        # group-ahead is written by finish_skip, only once the skip is final: a doubt in it runs everything, and
        # the conclusion must not record a proof then.
        group_ahead_of="$base_commit"
        files="$paths"
        finish_skip inert
        ;;
      1) echo "push_skip: the group's own diff from ${group_base:0:12} is relevant for $MODULE" ;;
      *) doubt "ci_scope.sh failed (exit $rc) on the group's own diff" ;;
    esac
  fi
fi

# ---- Rule 1: inert since green ----
proof1=""
why1=""
inert_commits="$SHA"
n=0
while read -r s; do
  [ "$s" = "$SHA" ] && continue
  n=$((n + 1))
  # The classifier of the ancestor under test, never this push's own copy.
  git show "$s:.github/ci_scope.sh" >"$scope" 2>/dev/null || { echo "push_skip: ${s:0:12} has no .github/ci_scope.sh"; break; }
  paths="$(git diff --no-renames --name-only "$s" "$SHA")" || doubt "git diff ${s:0:12} $SHA failed"
  if [ -n "$paths" ]; then
    rc=0
    classify "$scope" "$MODULE" "$paths" >/dev/null || rc=$?
    case "$rc" in
      0) inert_commits="$inert_commits $s" ;;
      1) why1="the diff from ${s:0:12} to ${SHA:0:12} is relevant"; echo "push_skip: $why1"; break ;;
      *) doubt "ci_scope.sh failed (exit $rc) at ${s:0:12}" ;;
    esac
  else
    inert_commits="$inert_commits $s"
  fi
  rc=0
  id="$(passing_push_run "$s")" || rc=$?
  [ "$rc" -eq 0 ] || doubt "listing the runs of ancestor ${s:0:12} failed"
  if [ -n "$id" ]; then
    proof1="$s $id"
    files="$paths"
    break
  fi
done < <(git rev-list --first-parent --max-count="$((max + 1))" "$SHA")

if [ -n "$proof1" ]; then
  read -r s id <<<"$proof1"
  if [ -n "$files" ] && key="$(touches_cache_key "$files")"; then
    # The cache keys changed: main's run must run and save the new caches.
    summary "$MODULE jobs run: $key changed since ${s:0:12} and is hashed into a cache key (only main saves it)"
    emit skip false
    emit inert-since-green false
    if [ -n "$lint_mode" ]; then emit lint true; emit ops true; fi
    exit 0
  fi
  summary "$MODULE jobs skipped, proof-of: $s ($server/$REPO/actions/runs/$id passed $PROOF_JOB there; the diff to $SHA is inert, $n commits back; the nightly still runs everything)"
  emit proof-of "$s"
  # An empty diff is the same tree: nothing is relevant to lint or ops.
  if [ -z "$files" ]; then
    emit inert-since-green true
    emit skip true
    if [ -n "$lint_mode" ]; then emit lint false; emit ops false; fi
    exit 0
  fi
  finish_skip inert
fi

# ---- Rule 2: the same tree as a passed pull request run ----
parent="$(git rev-parse -q --verify "$SHA^1" 2>/dev/null)" || run_all "no first parent and no proof within $n commits"
own="$(git diff --no-renames --name-only "$parent" "$SHA")" || doubt "git diff of $SHA failed"
if key="$(touches_cache_key "$own")"; then
  run_all "$key changed in this commit and is hashed into a cache key (only main saves it)"
fi
ids=""
# A merge commit names the pull request it merged, and rule 3 reads that one's runs, in seconds
# (30 runs took 50).
if ! git rev-parse -q --verify "$SHA^2" >/dev/null 2>&1; then
  ids="$(list_runs pull_request --limit "$pr_runs")" || doubt "listing the pull request runs failed"
fi
for id in $ids; do
  jobs="$(gh run view "$id" --repo "$REPO" --json jobs)" || doubt "reading pull request run $id failed"
  tree="$(tested_tree "$jobs")"
  [ -n "$tree" ] && [ "$tree" = "$head_tree" ] || continue
  rc=0
  proof_job_passed "$id" || rc=$?
  [ "$rc" -ne 2 ] || doubt "reading pull request run $id failed"
  [ "$rc" -eq 0 ] || continue
  rc=0
  from_this_repo "$id" || rc=$?
  [ "$rc" -ne 2 ] || doubt "reading pull request run $id failed"
  [ "$rc" -eq 0 ] || continue
  summary "$MODULE jobs skipped, proof-of tree $head_tree: pull request run $server/$REPO/actions/runs/$id tested this exact tree and passed $PROOF_JOB (the nightly still runs everything)"
  emit proof-run "$server/$REPO/actions/runs/$id"
  finish_skip tree
done

# ---- Rule 3: inert since the tree a passed pull request run tested ----
why3=""
n3=0
for s in $inert_commits; do
  [ "$n3" -lt "$pr_ancestors" ] || break
  n3=$((n3 + 1))
  merged="$(git rev-parse -q --verify "$s^2" 2>/dev/null)" || continue
  since="$(git diff --no-renames --name-only "$s^1" "$SHA")" || doubt "git diff ${s:0:12}^1 $SHA failed"
  # The walk only goes back, so a key changed here is changed for every older commit too.
  if key="$(touches_cache_key "$since")"; then
    why3="; $key changed since ${s:0:12} and is hashed into a cache key (only main saves it)"
    break
  fi
  ids="$(list_runs pull_request --commit "$merged" --limit 5)" || doubt "listing the runs of ${merged:0:12} failed"
  for id in $ids; do
    jobs="$(gh run view "$id" --repo "$REPO" --json jobs)" || doubt "reading pull request run $id failed"
    tree="$(tested_tree "$jobs")"
    [ -n "$tree" ] || continue
    rc=0
    proof_job_passed "$id" || rc=$?
    [ "$rc" -ne 2 ] || doubt "reading pull request run $id failed"
    [ "$rc" -eq 0 ] || continue
    rc=0
    from_this_repo "$id" || rc=$?
    [ "$rc" -ne 2 ] || doubt "reading pull request run $id failed"
    [ "$rc" -eq 0 ] || continue
    paths="$(tree_diff "$tree")" || doubt "comparing with tree $tree of run $id failed"
    if [ -n "$paths" ]; then
      if grep -qxF .github/ci_scope.sh <<<"$paths"; then
        echo "push_skip: run $id tested another classifier"
        continue
      fi
      if key="$(touches_cache_key "$paths")"; then continue; fi
      git show "$SHA:.github/ci_scope.sh" >"$scope" 2>/dev/null || doubt "$SHA has no .github/ci_scope.sh"
      rc=0
      verdict="$(classify "$scope" "$MODULE" "$paths")" || rc=$?
      case "$rc" in
        0) ;;
        1) echo "push_skip: the tree of run $id differs: $verdict"; continue ;;
        *) doubt "ci_scope.sh failed (exit $rc) on the tree of run $id" ;;
      esac
    fi
    files="$paths"
    summary "$MODULE jobs skipped, proof-of tree $tree: pull request run $server/$REPO/actions/runs/$id (merged as ${s:0:12}) passed $PROOF_JOB on it, and the $(grep -c . <<<"$paths" || true) files that differ in $SHA are inert (the nightly still runs everything)"
    emit proof-run "$server/$REPO/actions/runs/$id"
    finish_skip tree
  done
done
run_all "${why1:-no ancestor within $n commits is green and inert}, and no pull request run tested tree $head_tree or one that differs in inert files only$why3"
