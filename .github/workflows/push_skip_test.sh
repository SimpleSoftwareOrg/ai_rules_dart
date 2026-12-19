#!/usr/bin/env bash
# Tests push_skip.sh (the `changes` jobs of dart-ci.yaml and flutter-ci.yaml, on a push to main or a merge group)
# against a fake `gh` on PATH and a real git repository whose `.github/ci_scope.sh` is the
# repository's own classifier. Offline, seconds.
set -o errexit -o nounset -o pipefail
export LC_ALL=C

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/push_skip.sh"
classifier="$(cd "$here/.." && pwd)/ci_scope.sh"
work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work"' EXIT
PASS=0
FAILS=0
ok() { PASS=$((PASS + 1)); }
bad() {
  FAILS=$((FAILS + 1))
  echo "FAIL $*"
}

export HOME="$work/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$work/gitconfig"
mkdir -p "$HOME" "$work/bin" "$work/data"
: >"$GIT_CONFIG_GLOBAL"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

# Fake gh. `run list --event E [--commit C]` applies the --jq filter to data/list.E[.C] (default
# []); `run view ID` prints data/jobs.ID (exit 1 when absent); data/fail makes every call fail.
# `api .../git/trees/T` lists the tree T of the test repository (data/truncated, data/fail-trees).
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
set -o errexit -o nounset -o pipefail
d="$FAKE_DATA"
[ ! -f "$d/fail" ] || { echo "gh: boom" >&2; exit 1; }
echo "$*" >>"$d/calls"
if [ "$1" = api ]; then
  case "$2" in
    */git/trees/*)
      [ ! -f "$d/fail-trees" ] || { echo "gh: boom" >&2; exit 1; }
      t="${2##*/git/trees/}"
      git -C "$FAKE_REPO" -c core.quotePath=false ls-tree -r "${t%%\?*}" | jq -R --argjson cut "$([ -f "$d/truncated" ] && echo true || echo false)" -n \
        '{truncated: $cut, tree: [inputs | split("\t") as [$m, $p] | ($m | split(" ")) as [$mode, $type, $sha] | {mode: $mode, type: $type, sha: $sha, path: $p}]}'
      ;;
    *) cat "$d/from" 2>/dev/null || echo o/r ;;
  esac
  exit 0
fi
commit="" jq_expr="" id="" event=""
[ "$1 $2" = "run list" ] || [ "$1 $2" = "run view" ] || { echo "fake gh: $*" >&2; exit 2; }
verb="$2"
shift 2
[ "$verb" = view ] && { id="$1"; shift; }
while [ "$#" -gt 0 ]; do
  case "$1" in
    --commit) commit="$2"; shift 2 ;;
    --event) event="$2"; shift 2 ;;
    --jq) jq_expr="$2"; shift 2 ;;
    *) shift ;;
  esac
done
if [ "$verb" = view ]; then cat "$d/jobs.$id"; else
  f="$d/list.$event${commit:+.$commit}"
  [ -f "$f" ] || f="$d/empty"
  jq -r "$jq_expr" "$f"
fi
FAKE
chmod +x "$work/bin/gh"
echo '[]' >"$work/data/empty"
export PATH="$work/bin:$PATH" FAKE_DATA="$work/data"

repo="$work/repo"
export FAKE_REPO="$repo"
git init -q "$repo"
git -C "$repo" config user.email t@example.invalid
git -C "$repo" config user.name t
mkdir -p "$repo/.github"
cp "$classifier" "$repo/.github/ci_scope.sh"
commit_at() { # commit_at <path> <content>: prints the sha
  mkdir -p "$repo/$(dirname "$1")"
  printf '%s\n' "$2" >"$repo/$1"
  git -C "$repo" add -A
  git -C "$repo" commit -q -m "$1"
  git -C "$repo" rev-parse HEAD
}
tree_of() { git -C "$repo" rev-parse "$1^{tree}"; }
# green <sha> <run id> [job conclusion]: a push run on main of <sha> whose test job ran.
green() {
  printf '[{"databaseId": %s, "headBranch": "main", "conclusion": "success"}]\n' "$2" >"$work/data/list.push.$1"
  printf '{"jobs": [{"name": "changes", "conclusion": "success"}, {"name": "test (ubuntu-latest, shard 1)", "conclusion": "%s"}]}\n' "${3:-success}" >"$work/data/jobs.$2"
}
# green_skipped <sha> <run id>: a push run that passed with every module job skipped.
green_skipped() {
  printf '[{"databaseId": %s, "headBranch": "main", "conclusion": "success"}]\n' "$2" >"$work/data/list.push.$1"
  printf '{"jobs": [{"name": "changes", "conclusion": "success"}, {"name": "test (ubuntu-latest, shard 1)", "conclusion": "skipped"}]}\n' >"$work/data/jobs.$2"
}
# pr_run <tree> <run id> [test conclusion] [tree step conclusion]: a successful pull request run.
pr_run() {
  printf '[{"databaseId": %s, "headBranch": "claude/x", "conclusion": "success"}]\n' "$2" >"$work/data/list.pull_request"
  printf '{"jobs": [{"name": "changes (does Windows need to run?)", "conclusion": "success", "steps": [{"name": "tested-tree %s", "conclusion": "%s"}]}, {"name": "test (windows-latest, shard 1)", "conclusion": "%s"}]}\n' "$1" "${4:-success}" "${3:-success}" >"$work/data/jobs.$2"
}

c0="$(commit_at rules_dart/dart/defs.bzl a)"      # relevant
c1="$(commit_at README.md b)"                       # inert
c2="$(commit_at rules_flutter/docs/x.txt c)"        # inert for dart
c3="$(commit_at rules_dart/dart/private/x.bzl d)"   # relevant
c4="$(commit_at README.md e)"                       # inert
c5="$(commit_at LICENSE f)"                        # inert
c6="$(commit_at rules_dart/MODULE.bazel g)"         # a cache-key file

# case_ <name> <want skip> <want text in summary> <sha> <event> [VAR=value...]; sets $out, $sum.
out="$work/out" sum="$work/sum"
case_() {
  local name="$1" skip="$2" text="$3" sha="$4" event="$5" rc=0
  shift 5
  : >"$out"
  : >"$sum"
  (cd "$repo" && env MODULE=dart WORKFLOW=dart-ci.yaml PROOF_JOB='test (' EVENT="$event" SHA="$sha" REPO=o/r \
    GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY="$sum" "$@" bash "$script" >"$work/log" 2>&1) || rc=$?
  if [ "$rc" -ne 0 ]; then
    bad "$name: exit $rc: $(cat "$work/log")"
  elif ! grep -qx "skip=$skip" "$out"; then
    bad "$name: want skip=$skip, got $(tr '\n' ' ' <"$out") / $(cat "$sum")"
  elif ! grep -qF -- "$text" "$sum"; then
    bad "$name: summary lacks '$text': $(cat "$sum")"
  else ok; fi
}
want_out() { # want_out <name> <line>
  if grep -qx -- "$2" "$out"; then ok; else bad "$1: output lacks '$2': $(tr '\n' ' ' <"$out")"; fi
}
reset() { rm -f "$work"/data/list.* "$work"/data/jobs.* "$work/data/fail" "$work/data/from" "$work/data/truncated" "$work/data/fail-trees"; }

# 1. Inert since green: skip, the proof commit in the summary and the output.
reset
green "$c1" 11
case_ inert_since_green true "proof-of: $c1" "$c2" push
want_out inert_since_green_output "proof-of=$c1"
want_out inert_since_green_sweep "inert-since-green=true"
# Inert since a green push, which ran them: the main-only jobs skip too (main_only_of is defined below).
inert_out="$work/inert.out"
cp "$out" "$inert_out"
# The summary links the run.
grep -qF "o/r/actions/runs/11" "$sum" && ok || bad "summary lacks the run link"
# 2. Relevant since green: run. 3. Green three pushes back with a relevant change (c3) in the middle:
# the whole diff is classified, not the last commit.
reset
green "$c2" 12
case_ relevant_since_green false "the diff from" "$c4" push
reset
green "$c2" 14
case_ relevant_in_the_middle_runs false "the diff from" "$c5" push
# 4. Same tree as a passed pull request run: skip, with the run's link.
reset
pr_run "$(tree_of "$c5")" 21
case_ same_tree_as_pr_run true "actions/runs/21" "$c5" push
want_out same_tree_output "proof-run=https://github.com/o/r/actions/runs/21"
want_out same_tree_no_sweep_proof "inert-since-green=false"
# The jobs that pull requests never run (Dart's test-windows-main and e2e-floor, Flutter's e2e-windows) still run on this
# push: the pull request run that proves its tree did not run them. Each workflow's own lines decide, run on this output.
main_only_of() { # main_only_of <workflow>: what its `changes` step makes of $out, as the job's output reads it
  local wf="$here/$1" lines got="$work/main_only.out"
  : >"$got"
  if [ "$1" = dart-ci.yaml ]; then
    lines="$(grep -F 'main_only="$(if grep -qx' "$wf" | sed 's/^ *//')"
    [ -n "$lines" ] || { echo "none"; return; }
    (main_only=true; eval "$lines"; echo "$main_only")
  else
    lines="$(grep -F 'then echo "main_only=true"' "$wf" | sed 's/^ *//')"
    [ -n "$lines" ] || { echo "none"; return; }
    (GITHUB_OUTPUT="$got"; eval "$lines")
    # The job output: main_only || windows, and the skip branch writes windows=false.
    if grep -qx 'main_only=true' "$got"; then echo true; else echo false; fi
  fi
}
for wf in dart-ci.yaml flutter-ci.yaml; do
  [ "$(main_only_of "$wf")" = true ] && ok || bad "$wf: a push whose tree a pull request run proved skips the jobs that pull requests never run"
done
# 5. Same tree but the PR run's test job failed, was skipped, or the tree step failed: run.
reset
pr_run "$(tree_of "$c5")" 22 failure
case_ same_tree_failed_job false "no pull request run tested tree" "$c5" push
reset
pr_run "$(tree_of "$c5")" 23 skipped
case_ same_tree_skipped_job false "no pull request run tested tree" "$c5" push
reset
pr_run "$(tree_of "$c5")" 24 success failure
case_ same_tree_unrecorded false "no pull request run tested tree" "$c5" push
# The same tree from a fork's run (its workflow is the fork's own): no proof.
reset
pr_run "$(tree_of "$c5")" 25
echo fork/r >"$work/data/from"
case_ same_tree_from_a_fork false "no pull request run tested tree" "$c5" push
# The same proof with the job names each workflow really has: its `changes` job, and the first job its
# PROOF_JOB names (`name:` up to the first expression, which is what a run shows before the matrix values).
job_name() { # job_name <workflow> <job id>
  awk -v j="  $2:" '$0 == j { on = 1; next } /^  [A-Za-z0-9_-]+:$/ { on = 0 } on && /^    name: / { sub(/^    name: /, ""); print; exit }' "$here/$1"
}
for spec in dart:dart-ci.yaml flutter:flutter-ci.yaml; do
  mod="${spec%%:*}" wf="${spec#*:}"
  changes="$(job_name "$wf" changes)"
  proof="$(sed -n "s/.*PROOF_JOB='\([^']*\)'.*/\1/p" "$here/$wf" | head -n 1)"
  real="$(grep -E '^    name: ' "$here/$wf" | sed 's/^    name: //' | grep -F -m1 -- "$proof" || true)"
  case "$real" in "$proof"*) ok ;; *) bad "$wf: no job is named '$proof...' (PROOF_JOB)" ;; esac
  [ -n "$changes" ] || bad "$wf: the changes job has no name"
  reset
  printf '[{"databaseId": 40, "headBranch": "claude/x", "conclusion": "success"}]\n' >"$work/data/list.pull_request"
  jq -n --arg c "$changes" --arg t "tested-tree $(tree_of "$c3")" --arg p "${real%%\$*}" \
    '{jobs: [{name: $c, conclusion: "success", steps: [{name: $t, conclusion: "success"}]}, {name: $p, conclusion: "success"}]}' >"$work/data/jobs.40"
  case_ "same_tree_real_names_$mod" true "actions/runs/40" "$c3" push MODULE="$mod" WORKFLOW="$wf" PROOF_JOB="$proof"
done
# A run of another workflow is not listed by `--workflow`, so no data: run.
reset
case_ same_tree_other_workflow false "no pull request run tested tree" "$c5" push
# 6. Two PRs merged one after the other: the tree is one neither tested.
reset
pr_run "$(tree_of "$c4")" 25
case_ merged_in_turn_untested_tree false "no pull request run tested tree" "$c5" push
# 7. No green commit within the bound.
reset
green "$c1" 26
case_ no_green_within_bound false "no ancestor within 1 commits" "$c5" push PUSH_SKIP_ANCESTORS=1
# 8. gh failure, shallow checkout, non-push events.
reset
green "$c1" 27
touch "$work/data/fail"
case_ gh_failure false "failed" "$c2" push
reset
green "$c1" 28
for ev in workflow_dispatch schedule pull_request; do
  case_ "event_$ev" false "a $ev run always runs everything" "$c2" "$ev"
done
shallow="$work/shallow"
git clone -q --depth 1 "file://$repo" "$shallow"
: >"$out"
: >"$sum"
(cd "$shallow" && env MODULE=dart WORKFLOW=dart-ci.yaml PROOF_JOB='test (' EVENT=push SHA="$c5" REPO=o/r \
  GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY="$sum" bash "$script" >"$work/log" 2>&1)
if grep -qx skip=false "$out" && grep -q shallow "$sum"; then ok; else bad "shallow checkout: $(cat "$sum")"; fi
# 9. A changed cache-key file runs the module, by either proof.
reset
green "$c5" 29
CK='rules_dart/MODULE.bazel
rules_dart/MODULE.bazel.lock'
case_ cache_key_changed_since_green false "hashed into a cache key" "$c6" push PUSH_SKIP_CACHE_KEYS="$CK"
reset
pr_run "$(tree_of "$c6")" 30
case_ cache_key_changed_same_tree false "hashed into a cache key" "$c6" push PUSH_SKIP_CACHE_KEYS="$CK"
# 10. The classifier is the proof commit's, never the pushed commits' own copy.
reset
cp "$repo/.github/ci_scope.sh" "$work/ci_scope.orig"
green "$c6" 31
printf '#!/usr/bin/env bash\necho inert\nexit 0\n' >"$repo/.github/ci_scope.sh"
git -C "$repo" add -A
git -C "$repo" commit -q -m "classifier calls everything inert"
cx="$(git -C "$repo" rev-parse HEAD)"
case_ edited_classifier_still_runs false "the diff from" "$cx" push
# 11. A green run that itself skipped its jobs is no proof (the walk goes past it).
reset
green_skipped "$c4" 32
case_ skipped_run_is_no_proof false "no ancestor" "$c5" push PUSH_SKIP_ANCESTORS=2
# The chain: the skipped run is passed over, an older real run proves an inert diff.
cp "$work/ci_scope.orig" "$repo/.github/ci_scope.sh"
c7="$(commit_at README.md h)"
reset
green "$c7" 34
c8="$(commit_at README.md i)"
green_skipped "$c8" 35
c9="$(commit_at README.md j)"
case_ chain_past_skipped_run true "proof-of: $c7" "$c9" push
# Lint and ops answers with PUSH_SKIP_LINT: an inert diff for dart that the lint reads.
c10="$(commit_at rules_flutter/flutter/x.bzl k)"   # inert for dart, relevant for lint
reset
green "$c9" 36
case_ lint_relevant_since_green true "proof-of: $c9" "$c10" push PUSH_SKIP_LINT=1 OPS_RE='^ops/ci-runner/'
want_out lint_output "lint=true"
want_out ops_output "ops=false"
c11="$(commit_at README.md l)"
reset
green "$c10" 37
case_ lint_inert true "proof-of: $c10" "$c11" push PUSH_SKIP_LINT=1 OPS_RE='^ops/ci-runner/'
want_out lint_inert_output "lint=false"
# A push needs the whole history. In an expression 0 is false, so `x && 0 || 2` is always 2.
for wf in dart-ci.yaml flutter-ci.yaml; do
  depth="$(awk '$0 == "  changes:" { on = 1; next } /^  [A-Za-z0-9_-]+:$/ { on = 0 } on && /fetch-depth:/ { print; exit }' "$here/$wf")"
  case "$depth" in
    *"github.event_name == 'pull_request' && 2 || 0 }}"* | *"fetch-depth: 0 "*) ok ;;
    *) bad "$wf: the changes job must check out a push in full, got: $depth" ;;
  esac
done
# The two legs that save main's disk caches run on the `caches` output, and only an inert diff stops them.
flutter_ci="$here/flutter-ci.yaml"
for leg in $(awk '/^  [a-z0-9-]+:$/ { job = $1; sub(":", "", job) } /actions\/disk-cache-save$/ { print job }' "$flutter_ci"); do
  if awk -v j="  $leg:" '$0 == j { on = 1; next } /^  [a-z0-9-]+:$/ { on = 0 } on && /^    if:/' "$flutter_ci" | grep -qF "needs.changes.outputs.caches == 'true'"; then ok; else bad "caches: $leg saves a disk cache but does not run on the caches output"; fi
done
# Run answers lint and ops true.
reset
case_ run_all_lint false "no ancestor" "$c11" push PUSH_SKIP_LINT=1 OPS_RE='^x' PUSH_SKIP_ANCESTORS=1
want_out run_all_lint_out "lint=true"
want_out run_all_ops_out "ops=true"

# 12. Rule 3: a pull request run tested a tree that differs from main's in inert files only.
# merge_pr <path> <content> [<path on main between the run and the merge>]: a branch with one commit,
# tested on main as it was, then merged. Sets $tested (the tree of the run), $head2 and $merge.
merge_pr() {
  local base
  base="$(git -C "$repo" rev-parse HEAD)"
  git -C "$repo" checkout -q -b pr
  head2="$(commit_at "$1" "$2")"
  tested="$(git -C "$repo" merge-tree --write-tree "$base" "$head2")"
  git -C "$repo" checkout -q -
  [ -z "${3:-}" ] || commit_at "$3" "between $2" >/dev/null
  git -C "$repo" merge -q --no-ff -m "merge $2" pr
  git -C "$repo" branch -q -D pr
  merge="$(git -C "$repo" rev-parse HEAD)"
}
# tested_run <run id> [test conclusion]: the run of $head2 on the tree $tested.
tested_run() {
  pr_run "$tested" "$@"
  mv "$work/data/list.pull_request" "$work/data/list.pull_request.$head2"
}
no3="differs in inert files only"
commit_at "rules_dart/dart/fixtures/übersicht neu.json" x >/dev/null # git quotes this name by default
merge_pr rules_dart/dart/a.bzl a1 README.md
m1="$merge"
reset
tested_run 50
case_ tested_tree_plus_inert true "actions/runs/50 (merged as ${m1:0:12})" "$m1" push PUSH_SKIP_LINT=1 OPS_RE='^ops/ci-runner/'
want_out tested_tree_output "proof-run=https://github.com/o/r/actions/runs/50"
want_out tested_tree_no_sweep_proof "inert-since-green=false"
want_out tested_tree_lint "lint=false"
# The same run when its jobs were skipped, when it is a fork's, and when the trees cannot be compared.
reset
tested_run 51 skipped
case_ tested_tree_skipped_job false "$no3" "$m1" push
reset
tested_run 52
echo fork/r >"$work/data/from"
case_ tested_tree_from_a_fork false "$no3" "$m1" push
for doubt in truncated fail-trees; do
  reset
  tested_run 53
  touch "$work/data/$doubt"
  case_ "tested_tree_$doubt" false "comparing with tree" "$m1" push
done
# The same tree, for a merge commit.
merge_pr rules_dart/dart/a2.bzl a2
reset
tested_run 59
case_ tested_tree_same true "the 0 files that differ" "$merge" push
merge_pr rules_dart/dart/a.bzl a3 README.md
m1="$merge"
# The chain: an inert commit after a commit that was itself skipped for its pull request's run.
m2="$(commit_at README.md after)"
reset
tested_run 54
green_skipped "$m1" 55
case_ chain_past_tested_tree true "(merged as ${m1:0:12})" "$m2" push
# A difference the lint reads is linted.
m3="$(commit_at rules_flutter/flutter/y.bzl y)"
case_ tested_tree_lint_relevant true "actions/runs/54" "$m3" push PUSH_SKIP_LINT=1 OPS_RE='^ops/ci-runner/'
want_out tested_tree_lint_relevant_output "lint=true"
# A relevant commit after it, and the bound.
case_ tested_tree_bound false "$no3" "$m3" push PUSH_SKIP_PR_ANCESTORS=2
m4="$(commit_at rules_dart/dart/b.bzl b1)"
case_ relevant_after_tested_tree false "$no3" "$m4" push
# Two relevant pull requests merged one after the other: neither run saw the other's change.
merge_pr rules_dart/dart/c.bzl c1 rules_dart/dart/d.bzl
reset
tested_run 56
case_ relevant_between_run_and_merge false "$no3" "$merge" push
# A cache key changed by the pull request, or between its run and the merge.
merge_pr rules_dart/MODULE.bazel k1 README.md
reset
tested_run 57
case_ tested_tree_cache_key false "hashed into a cache key" "$merge" push PUSH_SKIP_CACHE_KEYS="$CK"
# The classifier changed between the run and the merge, to one that calls everything inert.
merge_pr rules_dart/dart/e.bzl e1
git -C "$repo" reset -q --hard "$merge^1"
printf '#!/usr/bin/env bash\necho inert\nexit 0\n' >"$repo/.github/ci_scope.sh"
commit_at rules_dart/dart/f.bzl f1 >/dev/null
git -C "$repo" merge -q --no-ff -m "merge e1" "$head2"
reset
tested_run 58
case_ tested_tree_other_classifier false "$no3" "$(git -C "$repo" rev-parse HEAD)" push

# The cache-key lists in the workflows are exactly the files their `hashFiles` calls name. dart-ci saves no
# cache with such a key, so it has neither.
repo_root="$(cd "$here/../.." && pwd)"
for wf in dart-ci flutter-ci; do
  f="$here/$wf.yaml"
  hashed="$({ grep -o "hashFiles([^)]*)" "$f" || true; } | { grep -o "'[^']*'" || true; } | tr -d "'" | sort -u)"
  listed="$(awk '/PUSH_SKIP_CACHE_KEYS: \|/ {on=1; next} on && /^ *[A-Za-z_]+:/ {on=0} on {gsub(/^ +/, ""); if (NF) print}' "$f" | sort -u)"
  if { [ -n "$hashed" ] || [ "$wf" = dart-ci ]; } && [ "$hashed" = "$listed" ]; then ok; else
    bad "$wf.yaml: PUSH_SKIP_CACHE_KEYS differs from the hashFiles arguments. hashFiles: $(echo "$hashed" | wc -l) files, listed: $(echo "$listed" | wc -l)"
  fi
done
: "$repo_root"

# Pushes to main share one concurrency group (only the newest push matters: a newer one replaces the one that waits);
# every other run on main (the nightly, a dispatch: the release gate's proofs) has a group of its own, so it never
# waits behind a push or is replaced by one. Nothing on main or on a tag is cancelled in progress.
for wf in dart-ci flutter-ci; do
  group="$(awk '/^concurrency:/ {on=1; next} /^[a-z]/ {on=0} on && /^  group:/' "$here/$wf.yaml")"
  cancel="$(awk '/^concurrency:/ {on=1; next} /^[a-z]/ {on=0} on && /^  cancel-in-progress:/' "$here/$wf.yaml")"
  # shellcheck disable=SC2016 # the braces are the workflow's
  case "$group" in
    *"main' && github.event_name != 'push' && format('::{0}', github.run_id) || '' }}" | *"main' && github.event_name != 'push' && format('::{0}', github.run_id) || ''}}") ok ;;
    *) bad "$wf.yaml: a nightly or a dispatch on main shares the group of the pushes, or the pushes have none: $group" ;;
  esac
  # A pull request's group is keyed by its number: a branch name (head_ref) can be `refs/heads/main` or `main`.
  case "$group" in
    *"github.event.pull_request.number > 0 && format('pr-{0}', github.event.pull_request.number)"*) ok ;;
    *) bad "$wf.yaml: a pull request's group is not keyed by its number: $group" ;;
  esac
  case "$group" in
    *head_ref*) bad "$wf.yaml: the group reads the branch name of a pull request: $group" ;;
    *) ok ;;
  esac
  case "$cancel" in
    *"github.ref_type != 'tag' && github.ref"*"!= "*main*) ok ;;
    *) bad "$wf.yaml: a run on main or on a tag may be cancelled in progress: $cancel" ;;
  esac
done

# 13. Rule 0, the merge queue: a push whose very commit a merge group run tested and passed skips, and the main-only
# jobs with it (that run ran them). queued_run <sha> <run id> [conclusion] [status] [branch]: a merge_group run.
queued_run() {
  printf '[{"databaseId": %s, "headBranch": "%s", "status": "%s", "conclusion": "%s"}]\n' "$2" "${5:-gh-readonly-queue/main/pr-7-$1}" \
    "${4:-completed}" "${3:-success}" >"$work/data/list.merge_group.$1"
}
reset
queued_run "$c5" 50
case_ merge_group_proves true "merge group run https://github.com/o/r/actions/runs/50 tested this exact commit" "$c5" push
want_out merge_group_flag "merge-group=true"
want_out merge_group_run "proof-run=https://github.com/o/r/actions/runs/50"
want_out merge_group_not_inert "inert-since-green=false"
merge_group_out="$work/merge_group.out"
cp "$out" "$merge_group_out"
case_ merge_group_lint true "merge group run" "$c5" push PUSH_SKIP_LINT=1 OPS_RE='^x'
want_out merge_group_no_lint "lint=false"
want_out merge_group_no_ops "ops=false"
reset
queued_run "$c5" 51 failure
case_ merge_group_failed false "no pull request run tested tree" "$c5" push
reset
queued_run "$c5" 52 "" in_progress
case_ merge_group_still_going false "no pull request run tested tree" "$c5" push PUSH_SKIP_QUEUE_WAIT=0
reset
queued_run "$c5" 53 success completed gh-readonly-queue/release/pr-7-x
case_ merge_group_of_another_branch false "no pull request run tested tree" "$c5" push
reset
queued_run "$c4" 54
case_ merge_group_of_another_commit false "no pull request run tested tree" "$c5" push
reset
queued_run "$c5" 55
echo fork/r >"$work/data/from"
case_ merge_group_from_a_fork false "no pull request run tested tree" "$c5" push
reset
queued_run "$c6" 56
case_ merge_group_cache_key false "hashed into a cache key" "$c6" push PUSH_SKIP_CACHE_KEYS="$CK"
case_ merge_group_cache_key_before false "hashed into a cache key" "$c6" push PUSH_SKIP_CACHE_KEYS="$CK" PUSH_SKIP_BEFORE="$c4"
reset
queued_run "$c6" 57
case_ merge_group_cache_key_unchanged true "merge group run" "$c6" push PUSH_SKIP_CACHE_KEYS="$CK" PUSH_SKIP_BEFORE="$c6"
# A merge group run is no proof of itself, and a merge group takes the other rules as a push does.
reset
queued_run "$c5" 58
case_ merge_group_not_its_own_proof false "no pull request run tested tree" "$c5" merge_group
reset
green "$c1" 59
case_ merge_group_inert_since_green true "proof-of: $c1" "$c2" merge_group
for wf in dart-ci.yaml flutter-ci.yaml; do
  [ "$(out="$merge_group_out" main_only_of "$wf")" = false ] && ok || bad "$wf: a push that its merge group proved runs the main-only jobs again"
done

# 14. Rule G, the group ahead: a merge group whose pull request's own diff (merge_group.base_sha..HEAD) is inert for
# the module skips it; the group ahead, which the queue merges first, proves the rest. Replays #952's group of
# 2026-12-15: a rules_flutter-only pull request behind a rules_dart one (#948) ran all of Dart CI.
# merge_onto <base> <path> <content>: a pull request's one commit on <base>, merged onto it (method MERGE); prints the merge.
merge_onto() {
  local head
  git -C "$repo" checkout -q --detach "$1"
  head="$(commit_at "$2" "$3")"
  git -C "$repo" checkout -q --detach "$1"
  git -C "$repo" merge -q --no-ff -m "group $3" "$head"
  git -C "$repo" rev-parse HEAD
}
home_branch="$(git -C "$repo" symbolic-ref --short HEAD)"
main_tip="$(commit_at .github/ci_scope.sh "$(cat "$classifier")")" # the real classifier again (a case above replaced it)
ahead="$(merge_onto "$main_tip" rules_dart/dart/private/ahead.bzl 948)"             # the group ahead: a rules_dart pull request
g952="$(merge_onto "$ahead" rules_flutter/flutter/private/dev.bzl 952)"             # rules_flutter only, behind it
gdart="$(merge_onto "$ahead" rules_dart/dart/private/other.bzl dart-only)"          # the inverse: rules_dart only
gwf="$(merge_onto "$ahead" .github/workflows/dart-ci.yaml workflow)"              # a module's own workflow: never inert for it
gwf2="$(merge_onto "$ahead" .github/workflows/flutter-ci.yaml workflow2)"
gscope="$(merge_onto "$ahead" .github/ci_scope.sh 'cat >/dev/null; echo inert')"  # an edit of the classifier
gkey="$(merge_onto "$ahead" rules_flutter/MODULE.bazel key)"                       # a cache-key file of Flutter
# A base whose classifier calls everything inert for dart and fails for lint: the skip falls back to everything.
lint_base="$(merge_onto "$ahead" .github/ci_scope.sh 'cat >/dev/null; [ "$1" != lint ] || exit 2; echo inert')"
glint="$(merge_onto "$lint_base" rules_flutter/flutter/private/late.bzl late)"
git -C "$repo" checkout -q "$home_branch"
reset
case_ group_ahead_proves_dart true "dart jobs skipped, proved by group ahead $ahead" "$g952" merge_group PUSH_SKIP_GROUP_BASE="$ahead"
want_out group_ahead_output "group-ahead=$ahead"
want_out group_ahead_proof_of "proof-of=$ahead"
want_out group_ahead_main_only "inert-since-green=true"
case_ group_ahead_lint true "proved by group ahead" "$g952" merge_group PUSH_SKIP_GROUP_BASE="$ahead" PUSH_SKIP_LINT=1 OPS_RE='^x'
want_out group_ahead_lint_still_runs "lint=true"
case_ group_ahead_flutter_runs false "jobs run:" "$g952" merge_group PUSH_SKIP_GROUP_BASE="$ahead" MODULE=flutter WORKFLOW=flutter-ci.yaml PROOF_JOB='Unit tests'
case_ group_ahead_inverse_dart_runs false "jobs run:" "$gdart" merge_group PUSH_SKIP_GROUP_BASE="$ahead"
case_ group_ahead_inverse_flutter_runs false "jobs run:" "$gdart" merge_group PUSH_SKIP_GROUP_BASE="$ahead" MODULE=flutter WORKFLOW=flutter-ci.yaml PROOF_JOB='Unit tests'
case_ group_ahead_workflow_file false "jobs run:" "$gwf" merge_group PUSH_SKIP_GROUP_BASE="$ahead"
case_ group_ahead_workflow_file_flutter false "jobs run:" "$gwf2" merge_group PUSH_SKIP_GROUP_BASE="$ahead" MODULE=flutter WORKFLOW=flutter-ci.yaml PROOF_JOB='Unit tests'
case_ group_ahead_classifier_edit false "jobs run:" "$gscope" merge_group PUSH_SKIP_GROUP_BASE="$ahead"
case_ group_ahead_cache_key false "hashed into a cache key" "$gkey" merge_group PUSH_SKIP_GROUP_BASE="$ahead" PUSH_SKIP_CACHE_KEYS='rules_flutter/MODULE.bazel'
# group-ahead only once the skip is final: a doubt after the module's verdict runs everything and claims no proof.
case_ group_ahead_late_doubt false "ci_scope.sh lint failed" "$glint" merge_group PUSH_SKIP_GROUP_BASE="$lint_base" PUSH_SKIP_LINT=1 OPS_RE='^x'
if grep -q '^group-ahead=' "$out"; then bad "group_ahead_late_doubt: group-ahead written for a run that runs everything"; else ok; fi
# Only a merge group, only onto its own base, only with a base in the checkout.
case_ group_ahead_not_on_a_push false "jobs run:" "$g952" push PUSH_SKIP_GROUP_BASE="$ahead"
case_ group_ahead_without_a_base false "jobs run:" "$g952" merge_group
case_ group_ahead_another_base false "jobs run:" "$g952" merge_group PUSH_SKIP_GROUP_BASE="$main_tip"
grep -q "is not a merge onto the group's base" "$work/log" && ok || bad "group_ahead_another_base: no reason in the log: $(cat "$work/log")"
case_ group_ahead_unknown_base false "jobs run:" "$g952" merge_group PUSH_SKIP_GROUP_BASE=0123456789abcdef0123456789abcdef01234567
# Both workflows hand the base to push_skip.sh on merge groups only, and their conclusions record the proof.
for wf in dart-ci.yaml flutter-ci.yaml; do
  grep -qx '          PUSH_SKIP_GROUP_BASE: ${{ github.event.merge_group.base_sha }}' "$here/$wf" && ok || bad "$wf: no PUSH_SKIP_GROUP_BASE from merge_group.base_sha"
  grep -q 'jobs proved by group ahead \$BASE' "$here/$wf" && ok || bad "$wf: the conclusion does not record the proof by the group ahead"
  grep -qx '      group_ahead: ${{ steps.[a-z]*.outputs.group_ahead }}' "$here/$wf" && ok || bad "$wf: changes has no group_ahead output"
done

# The merge queue: a pull request runs the quick checks only, and every heavy job runs on the merge group, as on a push.
# The required checks (both conclusions, PR commit messages) report on merge groups.
for wf in dart-ci.yaml flutter-ci.yaml pr-commit-messages.yaml; do
  awk '/^on:/ {on=1; next} /^[a-z]/ {on=0} on && /^  merge_group:/ {f=1} END {exit !f}' "$here/$wf" && ok || bad "$wf: no merge_group trigger"
done
for spec in dart-ci.yaml:test dart-ci.yaml:test-windows dart-ci.yaml:quick-a dart-ci.yaml:quick-b dart-ci.yaml:quick-c \
  dart-ci.yaml:quick-d dart-ci.yaml:quick-e dart-ci.yaml:quick-f flutter-ci.yaml:unit-tests flutter-ci.yaml:e2e-linux-app \
  flutter-ci.yaml:e2e-linux-small flutter-ci.yaml:e2e-linux-integration flutter-ci.yaml:e2e-linux-android flutter-ci.yaml:e2e-linux-examples; do
  wf="${spec%%:*}" job="${spec#*:}"
  cond="$(awk -v j="  $job:" '$0 == j { on = 1; next } /^  [A-Za-z0-9_-]+:$/ { on = 0 } on && /^    if:/ { print; exit }' "$here/$wf")"
  case "$cond" in
    "    if: (github.event_name != 'pull_request' && "*) ok ;;
    *) bad "$wf: $job runs on pull requests (the merge queue runs it): $cond" ;;
  esac
done
cond="$(awk '$0 == "  flake-sweep:" { on = 1; next } /^  [A-Za-z0-9_-]+:$/ { on = 0 } on && /^    if:/ { print; exit }' "$here/flutter-ci.yaml")"
# Flutter's flake sweep only reports, on pushes to main and the nightly: never on a merge group, where one flake dropped
# a pull request from the queue and its slot wait held the head of the queue (2026-12-15).
case "$cond" in
  *merge_group*) bad "flutter-ci.yaml: flake-sweep runs on merge groups: $cond" ;;
  *"(github.event_name == 'push' || github.event_name == 'schedule') && needs.changes.outputs.sweep == 'true'"*) ok ;;
  *) bad "flutter-ci.yaml: flake-sweep is not the push's and the nightly's: $cond" ;;
esac
grep -A3 '^  flake-sweep:$' "$here/flutter-ci.yaml" >/dev/null && awk '$0 == "  flake-sweep:" { on = 1; next } /^  [A-Za-z0-9_-]+:$/ { on = 0 } on' "$here/flutter-ci.yaml" \
  | grep -qx '    continue-on-error: true' && ok || bad "flutter-ci.yaml: flake-sweep can fail its run"
grep -q '^          REPORT_ONLY: flake-sweep$' "$here/flutter-ci.yaml" && ok || bad "flutter-ci.yaml: the conclusion does not pass over flake-sweep"

# A doubt after the module's own verdict leaves skip=false as the only answer: the classifier calls the
# diff inert for dart and fails for lint.
d0="$(commit_at .github/ci_scope.sh 'cat >/dev/null; [ "$1" != lint ] || exit 2; echo inert')"
green "$d0" 900
d1="$(commit_at README.md late)"
case_ late_doubt false "ci_scope.sh lint failed" "$d1" push PUSH_SKIP_LINT=1 OPS_RE='^x'
if grep -qx 'skip=true' "$out"; then bad "late_doubt: skip=true left behind"; else ok; fi
# Inert since a green push (case 1): the main-only jobs skip.
for wf in dart-ci.yaml flutter-ci.yaml; do
  [ "$(out="$inert_out" main_only_of "$wf")" = false ] && ok || bad "$wf: a push inert since a green push runs the main-only jobs"
done
# The main-only jobs: a pull request never runs them, a push runs them on the `main_only` output. Dropping either part of
# the `if` fails here.
for spec in dart-ci.yaml:test-windows-main dart-ci.yaml:e2e-floor flutter-ci.yaml:e2e-windows; do
  wf="${spec%%:*}" job="${spec#*:}"
  cond="$(awk -v j="  $job:" '$0 == j { on = 1; next } /^  [A-Za-z0-9_-]+:$/ { on = 0 } on && /^    if:/ { print; exit }' "$here/$wf")"
  case "$cond" in
    *"github.event_name != 'pull_request' && needs.changes.outputs.main_only == 'true'"*) ok ;;
    *) bad "$wf: $job must run on no pull request and on every push but an inert one (main_only): $cond" ;;
  esac
done
# main_only from end to end: each workflow's own `changes` step (run with a stand-in push_skip.sh) and its job output.
# Only a draft and a push inert since a green push skip the main-only jobs; a nightly, a dispatch (a tag's among
# them) and every other push run them. A wrong default or a lost `||` in the output would skip them everywhere.
step_run() { # step_run <workflow> <step id>: the `run: |` text of that step of the job `changes`, dedented
  awk -v id="id: $2" '$0 == "  changes:" { job = 1; next } job && /^  [A-Za-z0-9_-]+:$/ { exit }
    job && index($0, id) { step = 1 } step && $0 == "        run: |" { run = 1; next }
    run { if ($0 != "" && $0 !~ /^          /) exit; sub(/^          /, ""); print }' "$here/$1"
}
output_of() { # output_of <workflow> <file>: the job output main_only, from the step outputs in the file
  local expr value="" ref
  expr="$(awk '$0 == "  changes:" { job = 1; next } job && /^  [A-Za-z0-9_-]+:$/ { exit } job && /^      main_only: / { sub(/^      main_only: /, ""); print; exit }' "$here/$1")"
  for ref in $(grep -oE 'steps\.[a-z_-]+\.outputs\.[a-z_]+' <<<"$expr"); do
    value="$(sed -n "s/^${ref##*.}=//p" "$2" | tail -n 1)"
    [ -z "$value" ] || break
  done
  echo "$value"
}
stage="$work/main-only"
mkdir -p "$stage/.github/workflows"
# The stand-in writes $PUSH_SKIP_SAYS, one line per word, as push_skip.sh writes its verdict.
printf '%s\n' '#!/usr/bin/env bash' 'for w in $PUSH_SKIP_SAYS; do echo "$w" >> "$GITHUB_OUTPUT"; done' >"$stage/.github/workflows/push_skip.sh"
for spec in dart-ci.yaml:classify flutter-ci.yaml:diff; do
  wf="${spec%%:*}"
  body="$(step_run "$wf" "${spec#*:}")"
  [ -n "$body" ] && ok || bad "$wf: no run block of the step ${spec#*:} in changes"
  for c in "nightly schedule false - true" "dispatch workflow_dispatch false - true" "dispatch_on_a_tag workflow_dispatch false - true" \
    "push_that_runs push false skip=false true" "push_proved_by_a_pull_request push false skip=true,inert-since-green=false true" \
    "push_inert_since_green push false skip=true,inert-since-green=true false" "draft pull_request true - false" \
    "push_proved_by_its_merge_group push false skip=true,inert-since-green=false,merge-group=true false" \
    "merge_group_that_runs merge_group false skip=false true" "merge_group_proved_by_a_pull_request merge_group false skip=true,inert-since-green=false true" \
    "merge_group_inert_since_green merge_group false skip=true,inert-since-green=true false" \
    "merge_group_proved_by_the_group_ahead merge_group false skip=true,inert-since-green=true,group-ahead=abc false"; do
    read -r name event draft says want <<<"$c"
    got_out="$work/main-only.$wf.$name"
    : >"$got_out"
    mkdir -p "$work/rt"
    (cd "$stage" && env EVENT="$event" EVENT_NAME="$event" DRAFT="$draft" GITHUB_OUTPUT="$got_out" RUNNER_TEMP="$work/rt" \
      GITHUB_REF="$([ "$name" = dispatch_on_a_tag ] && echo refs/tags/v1.0.0 || echo refs/heads/main)" \
      PUSH_SKIP_SAYS="$( [ "$says" = - ] || tr , ' ' <<<"$says")" bash -e -o pipefail -c "$body" >/dev/null 2>&1) \
      || { bad "$wf: $name: the changes step failed"; continue; }
    got="$(output_of "$wf" "$got_out")"
    [ "${got:-false}" = "$want" ] && ok || bad "$wf: $name: main_only is '${got}', want $want"
  done
done
echo "push_skip_test: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
