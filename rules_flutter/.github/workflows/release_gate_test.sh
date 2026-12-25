#!/usr/bin/env bash
# Tests release_gate.sh against a fake gh on PATH. Needs no network and runs in
# seconds: the poll interval and the waits are shortened through RELEASE_GATE_*.
set -o errexit -o nounset -o pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
gate="$here/release_gate.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

tag="v1.2.3"
sha="1111111111111111111111111111111111111111"
other="2222222222222222222222222222222222222222"

# The fake gh serves `gh run list --workflow X` from $FAKE_GH_DIR/X.json, or
# from X.atN.json on the Nth list call for X, and records `gh workflow run`
# calls in $FAKE_GH_DIR/dispatches. A dispatch makes X.dispatched.json (when it
# exists) the X.json that later list calls serve.
mkdir -p "$work/bin"
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
set -o errexit -o nounset -o pipefail
dir="$FAKE_GH_DIR"
case "$1 $2" in
  "run list")
    wf=""
    commit=""
    prev=""
    for arg in "$@"; do
      if [ "$prev" = --workflow ]; then wf="$arg"; fi
      if [ "$prev" = --commit ]; then commit="$arg"; fi
      prev="$arg"
    done
    calls=$(( $(cat "$dir/$wf.calls" 2>/dev/null || echo 0) + 1 ))
    echo "$calls" >"$dir/$wf.calls"
    if [ -f "$dir/$wf.at$calls.json" ]; then
      cat "$dir/$wf.at$calls.json"
    elif [ -f "$dir/$wf.$commit.json" ]; then
      cat "$dir/$wf.$commit.json"
    else
      cat "$dir/$wf.json"
    fi
    ;;
  "run view")
    if [ -f "$dir/jobs.json" ]; then cat "$dir/jobs.json"; else echo '{"jobs":[]}'; fi
    ;;
  "api repos/"*)
    # gh api repos/<repo>/check-runs/<job id>/annotations: recorded annotations of that job
    jobid="$(basename "$(dirname "$2")")"
    if [ -f "$dir/annotations.$jobid.json" ]; then cat "$dir/annotations.$jobid.json"; else echo '[]'; fi
    ;;
  "run rerun")
    echo "$*" >>"$dir/reruns"
    # a rerun makes every X.afterrerun.json the X.json that later list calls serve
    for f in "$dir"/*.afterrerun.json; do
      if [ -f "$f" ]; then cp "$f" "${f%.afterrerun.json}.json"; fi
    done
    ;;
  "workflow run")
    echo "$*" >>"$dir/dispatches"
    if [ -f "$dir/$3.dispatched.json" ]; then
      cp "$dir/$3.dispatched.json" "$dir/$3.json"
    fi
    ;;
  *)
    echo "fake gh: unexpected call: $*" >&2
    exit 2
    ;;
esac
FAKE
chmod +x "$work/bin/gh"

# mkrun <id> <event> <headBranch> <headSha> <status> <conclusion or ""> [title]: the title of a nightly and of a
# dispatch is that of a cold run unless given.
mkrun() {
  local created title
  created="$(printf '2026-11-04T00:%02d:00Z' "$1")"
  case "$2" in schedule | workflow_dispatch) title="Flutter Full (cold)" ;; *) title="fix: a commit" ;; esac
  jq -nc --argjson id "$1" --arg event "$2" --arg branch "$3" --arg sha "$4" \
    --arg status "$5" --arg conclusion "$6" --arg created "$created" --arg title "${7:-$title}" '{
      databaseId: $id, createdAt: $created, status: $status,
      conclusion: (if $conclusion == "" then null else $conclusion end),
      event: $event, headBranch: $branch, headSha: $sha, displayTitle: $title,
      url: ("https://github.com/example/repo/actions/runs/" + ($id | tostring))}'
}

# fixture <file> [run JSON...]: writes a JSON array holding the given runs.
fixture() {
  local file="$1"
  shift
  if [ "$#" -eq 0 ]; then
    echo '[]' >"$file"
    return
  fi
  printf '%s\n' "$@" | jq -s . >"$file"
}

# start_case <name>: a fresh fixture directory with no runs for either workflow.
start_case() {
  CASE="$1"
  D="$work/$1"
  failed=0
  mkdir -p "$D"
  fixture "$D/ci.yaml.json"
  fixture "$D/full.yaml.json"
}

fail() {
  echo "FAIL $CASE: $1"
  sed 's/^/    | /' "$D/out"
  failed=1
}

# run_gate [VAR=value ...]: runs the gate on the fixtures; sets RC.
run_gate() {
  RC=0
  env PATH="$work/bin:$PATH" FAKE_GH_DIR="$D" GH_TOKEN=test REPO=example/repo \
    RELEASE_GATE_POLL_SECONDS=0 RELEASE_GATE_WORKFLOWS="ci.yaml full.yaml" "$@" bash "$gate" "$tag" "$sha" >"$D/out" 2>&1 || RC=$?
  cd "$here"
}

dispatch_count() {
  if [ -f "$D/dispatches" ]; then wc -l <"$D/dispatches" | tr -d ' '; else echo 0; fi
}

want_exit() {
  [ "$RC" -eq "$1" ] || fail "exit $RC, want $1"
}

want_dispatches() {
  local n
  n="$(dispatch_count)"
  [ "$n" -eq "$1" ] || fail "$n dispatches, want $1"
}

want_dispatch() {
  grep -qF -- "$1" "$D/dispatches" 2>/dev/null || fail "no dispatch matching: $1"
}

want_no_dispatch_for() {
  if grep -qF -- "run $1 " "$D/dispatches" 2>/dev/null; then fail "unexpected dispatch of $1"; fi
}

want_output() {
  grep -qF -- "$1" "$D/out" || fail "output lacks: $1"
}

finish_case() {
  if [ "$failed" = 0 ]; then
    echo "ok   $CASE"
    PASS=$((PASS + 1))
  else
    FAILS=$((FAILS + 1))
  fi
}

PASS=0
FAILS=0
dispatch_pass="$(mkrun 21 workflow_dispatch "$tag" "$sha" completed success)"
dispatch_fail="$(mkrun 22 workflow_dispatch "$tag" "$sha" completed failure)"
dispatch_busy="$(mkrun 23 workflow_dispatch "$tag" "$sha" in_progress "")"

start_case nightly_both_reused
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
run_gate
want_exit 0
want_dispatches 0
want_output "release_gate: ci.yaml: cold run passed: schedule https://github.com/example/repo/actions/runs/11"
want_output "release_gate: full.yaml: cold run passed: schedule https://github.com/example/repo/actions/runs/12"
finish_case

start_case no_runs_dispatched_and_pass
fixture "$D/ci.yaml.dispatched.json" "$dispatch_pass"
fixture "$D/full.yaml.dispatched.json" "$dispatch_pass"
run_gate
want_exit 0
want_dispatches 2
want_dispatch "run ci.yaml --repo example/repo --ref refs/tags/$tag -f uncached=true"
want_dispatch "run full.yaml --repo example/repo --ref refs/tags/$tag -f uncached=true"
finish_case

start_case dispatch_fails
fixture "$D/ci.yaml.dispatched.json" "$dispatch_pass"
fixture "$D/full.yaml.dispatched.json" "$dispatch_fail"
run_gate
want_exit 1
want_dispatches 2
want_output "refusing to release $tag"
finish_case

start_case existing_dispatch_reused_when_done
fixture "$D/ci.yaml.json" "$dispatch_pass"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
run_gate
want_exit 0
want_dispatches 0
finish_case

start_case existing_dispatch_reused_while_running
fixture "$D/ci.yaml.json" "$dispatch_busy"
fixture "$D/ci.yaml.at2.json" "$dispatch_pass"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
run_gate
want_exit 0
want_dispatches 0
finish_case

start_case rerun_of_failed_jobs_passes_on_release_rerun
fixture "$D/ci.yaml.json" "$dispatch_fail"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
run_gate
want_exit 1
# The run's jobs are rerun in place; re-running Release then judges the new status.
fixture "$D/ci.yaml.json" "$dispatch_pass"
run_gate
want_exit 0
want_dispatches 0
finish_case

start_case schedule_on_other_sha_does_not_count
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$other" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$other" completed success)"
fixture "$D/ci.yaml.dispatched.json" "$dispatch_pass"
fixture "$D/full.yaml.dispatched.json" "$dispatch_pass"
run_gate
want_exit 0
want_dispatches 2
finish_case

start_case failed_schedule_does_not_count
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed failure)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
fixture "$D/ci.yaml.dispatched.json" "$dispatch_pass"
run_gate
want_exit 0
want_dispatches 1
want_dispatch "run ci.yaml --repo example/repo --ref refs/tags/$tag -f uncached=true"
want_no_dispatch_for full.yaml
finish_case

start_case mixed_only_full_dispatched
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.dispatched.json" "$dispatch_pass"
run_gate
want_exit 0
want_dispatches 1
want_dispatch "run full.yaml --repo example/repo --ref refs/tags/$tag -f uncached=true"
want_no_dispatch_for ci.yaml
want_output "release_gate: ci.yaml: cold run passed: schedule"
finish_case

start_case dispatched_run_never_completes_times_out
fixture "$D/ci.yaml.dispatched.json" "$dispatch_busy"
fixture "$D/full.yaml.dispatched.json" "$dispatch_busy"
run_gate RELEASE_GATE_DEADLINE_MINUTES=0
want_exit 1
want_output "timed out waiting for"
finish_case

start_case existing_dispatch_reported_as_a_full_tag_ref
fixture "$D/ci.yaml.json" "$(mkrun 21 workflow_dispatch "refs/tags/$tag" "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
run_gate
want_exit 0
want_dispatches 0
finish_case

start_case dispatched_run_never_appears
run_gate RELEASE_GATE_APPEAR_SECONDS=0
want_exit 1
want_output "did not appear"
finish_case

start_case dispatches_on_main_are_reused
fixture "$D/ci.yaml.json" "$(mkrun 21 workflow_dispatch main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 22 workflow_dispatch main "$sha" completed success)"
run_gate
want_exit 0
want_dispatches 0
finish_case

start_case nightly_in_progress_is_waited_for
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" in_progress "")"
fixture "$D/full.yaml.at2.json" "$(mkrun 12 schedule main "$sha" completed success)"
run_gate
want_exit 0
want_dispatches 0
want_output "release_gate: full.yaml: waiting for run https://github.com/example/repo/actions/runs/12 on this commit"
finish_case

# --- Runs that prove nothing ----------------------------------------------------------------------------------------
# no_proof <name> <run JSON...>: with these runs of CI listed for the tagged commit the gate starts a cold run on the
# tag, and that one decides.
no_proof() {
  local name="$1" result
  shift
  for result in success failure; do
    start_case "${name}_then_cold_$result"
    fixture "$D/ci.yaml.json" "$@"
    fixture "$D/ci.yaml.dispatched.json" "$@" "$(mkrun 50 workflow_dispatch "$tag" "$sha" completed "$result")"
    fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
    run_gate
    want_exit "$([ "$result" = success ] && echo 0 || echo 1)"
    want_dispatches 1
    want_dispatch "run ci.yaml --repo example/repo --ref refs/tags/$tag -f uncached=true"
    finish_case
  done
}
cold="Flutter CI (cold)"
# A pull request leaves a false entry in its cache and reverts that commit; its next run is green from the cache, so the
# push of the merge skips its jobs and is green too.
no_proof poisoned_cache "$(mkrun 30 pull_request topic "$sha" completed success)" "$(mkrun 31 push main "$sha" completed success)"
no_proof push_to_main_in_progress "$(mkrun 31 push main "$sha" in_progress "")"
no_proof failed_push_to_main "$(mkrun 31 push main "$sha" completed failure)"
# A title is proof only together with the event and the commit: a push is titled by its commit's subject, a pull request
# by its author, and the workflow file of a branch says what its author likes.
no_proof push_titled_cold "$(mkrun 31 push main "$sha" completed success "$cold")"
no_proof pull_request_titled_cold "$(mkrun 30 pull_request main "$sha" completed success "$cold")"
no_proof branch_push "$(mkrun 31 push topic "$sha" completed success "$cold")"
no_proof branch_dispatch "$(mkrun 21 workflow_dispatch topic "$sha" completed success)"
no_proof branch_named_like_the_tag "$(mkrun 21 workflow_dispatch "$tag" "$other" completed success)"
no_proof tag_named_main "$(mkrun 21 workflow_dispatch main "$other" completed success)"
no_proof branch_named_like_mains_ref "$(mkrun 21 workflow_dispatch refs/heads/main "$sha" completed success)"
# A dispatch with caches, and one that ran only some legs.
no_proof dispatch_with_caches "$(mkrun 21 workflow_dispatch "$tag" "$sha" completed success "Flutter CI")"
no_proof partial_dispatch "$(mkrun 21 workflow_dispatch "$tag" "$sha" completed success "Flutter Full (partial: Flutter Full (cold)")" \
  "$(mkrun 22 workflow_dispatch "$tag" "$sha" completed success "Flutter Full (cold) (partial: x)")"
no_proof schedule_of_another_branch "$(mkrun 12 schedule topic "$sha" completed success)"

# The temporary tag on which the tag workflow gets the runs before it makes the tag.
no_proof temporary_tag_of_another_commit "$(mkrun 21 workflow_dispatch "cold/rules_flutter-$other" "$sha" completed success)"
no_proof temporary_tag_moved_to_another_commit "$(mkrun 21 workflow_dispatch "cold/rules_flutter-$sha" "$other" completed success)"
no_proof push_of_a_temporary_tag "$(mkrun 21 push "cold/rules_flutter-$sha" "$sha" completed success "$cold")"
for ref in "cold/rules_flutter-$sha" "refs/tags/cold/rules_flutter-$sha"; do
  start_case "runs_from_before_the_tag_${ref%%/*}"
  fixture "$D/ci.yaml.json" "$(mkrun 21 workflow_dispatch "$ref" "$sha" completed success)"
  fixture "$D/full.yaml.json" "$(mkrun 22 workflow_dispatch "$ref" "$sha" completed success)"
  run_gate
  want_exit 0
  want_dispatches 0
  finish_case
done

# Without a green cold run the newest dispatch decides, not the order of the list: a newer one that runs is waited for,
# and behind a newer one that failed an older one does not count.
start_case newest_dispatch_wins_while_it_runs
fixture "$D/ci.yaml.json" "$(mkrun 41 workflow_dispatch "$tag" "$sha" in_progress "")" "$(mkrun 40 workflow_dispatch main "$sha" completed failure)"
fixture "$D/ci.yaml.at2.json" "$(mkrun 41 workflow_dispatch "$tag" "$sha" completed success)" "$(mkrun 40 workflow_dispatch main "$sha" completed failure)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
run_gate
want_exit 0
want_dispatches 0
finish_case
for result in failure cancelled; do
  start_case "newest_dispatch_wins_when_$result"
  fixture "$D/ci.yaml.json" "$(mkrun 40 workflow_dispatch main "$sha" in_progress "")" "$(mkrun 41 workflow_dispatch "$tag" "$sha" completed "$result")"
  fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
  run_gate RELEASE_GATE_DEADLINE_MINUTES=0
  want_exit 1
  want_dispatches 0
  want_output "runs/41 concluded '$result'"
  want_output "gh run rerun 41 --failed"
  finish_case
done

# The module's own workflow files are the default: this repository's runs are
# listed under `flutter-ci.yaml` and `flutter-full.yaml`, not `ci.yaml` and `full.yaml`.
start_case default_names_are_the_modules
fixture "$D/flutter-ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/flutter-full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
run_gate RELEASE_GATE_WORKFLOWS=
want_exit 0
want_dispatches 0
want_output "release_gate: flutter-ci.yaml: cold run passed: schedule"
want_output "release_gate: flutter-full.yaml: cold run passed: schedule"
finish_case

start_case default_names_dispatch_the_modules
fixture "$D/flutter-ci.yaml.dispatched.json" "$dispatch_pass"
fixture "$D/flutter-full.yaml.dispatched.json" "$dispatch_pass"
fixture "$D/flutter-ci.yaml.json"
fixture "$D/flutter-full.yaml.json"
run_gate RELEASE_GATE_WORKFLOWS=
want_exit 0
want_dispatches 2
want_dispatch "run flutter-ci.yaml --repo example/repo --ref refs/tags/$tag -f uncached=true"
want_dispatch "run flutter-full.yaml --repo example/repo --ref refs/tags/$tag -f uncached=true"
finish_case

start_case waiting_shows_the_runs_job_states
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 32 schedule main "$sha" in_progress "")"
fixture "$D/full.yaml.at2.json" "$(mkrun 32 schedule main "$sha" completed success)"
echo '{"jobs":[{"name":"test-macos (shard 1)","status":"queued"},{"name":"coverage","status":"in_progress"},{"name":"lint","status":"completed"},{"name":"sweep","status":"pending"}]}' >"$D/jobs.json"
run_gate
want_exit 0
want_output "run 32: 1 jobs done, 1 running, 2 queued (queued: test-macos (shard 1), sweep)"
finish_case

# --- Infrastructure failures (REL-01) -------------------------------------------------------------------------
# Annotations recorded from the real runs of 2026-12-06 (API JSON of check-runs/<job id>/annotations):
#   run 47601709901 (Flutter CI, push on the rules_flutter 0.47.0 sha): job 145939393894 `E2E Linux Android (gradle
#   models 1)` lost its runner and the fan-in job 145954733909 `Conclusion` failed with exit code 1;
#   run 47609282223 attempt 1: 145956697725 `E2E Linux Android (integration_android)` lost its runner, 145973609281 is
#   `Conclusion`; run 47615158522: 145973820868 / 145990413657, the same pair.
real_lost='[{"path":".github","start_line":1,"end_line":1,"annotation_level":"failure","title":"","message":"The hosted runner lost communication with the server. Anything in your workflow that terminates the runner process, starves it for CPU/Memory, or blocks its network access can cause this error.","raw_details":"","blob_href":"https://github.com/Mivr/ai_rules_dart/blob/x/.github"}]'
real_exit1='[{"path":".github","start_line":3,"end_line":3,"annotation_level":"failure","title":"","message":"Process completed with exit code 1.","raw_details":"","blob_href":"https://github.com/Mivr/ai_rules_dart/blob/x/.github"}]'
shutdown='[{"path":".github","start_line":1,"end_line":1,"annotation_level":"failure","title":"","message":"The runner has received a shutdown signal. This can happen when the runner service is stopped, or a manually started runner is canceled.","raw_details":""}]'
time_limit='[{"path":".github","blob_href":"https://github.com/Mivr/ai_rules_dart/blob/e8a20ad6634b363e8c3c5c08d6e7604d97158e18/.github","start_line":1,"start_column":null,"end_line":1,"end_column":null,"annotation_level":"failure","title":"","message":"The job has exceeded the maximum execution time of 30m0s","raw_details":""}]'  # job 145973582602 of run 47615025930, recorded
step_canceled='[{"path":".github","start_line":3,"end_line":3,"annotation_level":"failure","title":"","message":"The operation was canceled.","raw_details":""}]'
wfdir="$work/workflows"
mkdir -p "$wfdir"
printf 'on:\n  push:\n    continue-on-error: true\njobs:\n  e2e:\n    name: E2E\n  full:\n    name: full\n    uses: ./.github/workflows/callee.yaml\n  sweep:\n    name: Sweep (part ${{ matrix.part }})\n    continue-on-error: true\n  conclusion:\n    name: Conclusion\n    needs: [e2e]\n  maybe:\n    continue-on-error: ${{ inputs.rehearse }}\n  wild:\n    name: ${{ inputs.name }}\n    continue-on-error: true\n  tail:\n    name: Tail\n' >"$wfdir/ci.yaml"
printf 'jobs:\n  conclusion:\n    name: Conclusion\n  nightly-sweep:\n    continue-on-error: true\n    steps:\n      - run: x\n        continue-on-error: true\n  unit:\n    steps:\n      - run: x\n        continue-on-error: true\n' >"$wfdir/callee.yaml"
printf 'jobs:\n  conclusion:\n    needs: [e2e]\n' >"$wfdir/full.yaml"
printf 'jobs:\n  conclusion:\n    name: ${{ github.event.pull_request.draft && '"'"'CI (draft)'"'"' || '"'"'CI conclusion'"'"' }}\n' >"$wfdir/expr.yaml"
export RELEASE_GATE_WORKFLOW_DIR="$wfdir"

jobs_json() { # jobs_json <name:id:conclusion>...  (names without a colon)
  local out="" j n i c
  for j in "$@"; do
    IFS=: read -r n i c <<<"$j"
    out="$out{\"databaseId\":$i,\"name\":\"$n\",\"status\":\"completed\",\"conclusion\":\"$c\"},"
  done
  echo "{\"jobs\":[$out{\"databaseId\":1,\"name\":\"lint\",\"status\":\"completed\",\"conclusion\":\"success\"}]}"
}
want_reruns() {
  local n=0
  if [ -f "$D/reruns" ]; then n="$(wc -l <"$D/reruns" | tr -d ' ')"; fi
  [ "$n" -eq "$1" ] || fail "$n reruns, want $1"
}
# infra_case <name> <annotations of job 5001>: a dispatched ci run failed on job 5001 and its Conclusion (5099); the
# rerun passes.
infra_case() {
  start_case "$1"
  fixture "$D/ci.yaml.json" "$dispatch_fail"
  fixture "$D/ci.yaml.afterrerun.json" "$dispatch_pass"
  fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
  jobs_json "gradle models 1:5001:failure" "Conclusion:5099:failure" >"$D/jobs.json"
  echo "$2" >"$D/annotations.5001.json"
  echo "$real_exit1" >"$D/annotations.5099.json"
}

# The real pair of run 47601709901: the lost-runner leg plus the failed fan-in job.
start_case real_incident_pair_is_rerun
fixture "$D/ci.yaml.json" "$(mkrun 13 schedule main "$sha" completed failure)"
fixture "$D/ci.yaml.afterrerun.json" "$(mkrun 13 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
jobs_json "E2E Linux Android (gradle models 1):145939393894:failure" "Conclusion:145954733909:failure" >"$D/jobs.json"
echo "$real_lost" >"$D/annotations.145939393894.json"
echo "$real_exit1" >"$D/annotations.145954733909.json"
run_gate
want_exit 0
want_reruns 1
want_dispatches 0
want_output "job 'Conclusion' (145954733909): the fan-in job; set aside"
want_output "job 'E2E Linux Android (gradle models 1)' (145939393894): runner lost ('The hosted runner lost communication with the server"
want_output "reran the failed jobs of https://github.com/example/repo/actions/runs/13 (retry 1 of 1"
finish_case

infra_case lost_runner_is_rerun_and_the_gate_passes "$real_lost"
run_gate
want_exit 0
want_reruns 1
want_dispatches 0
finish_case

# A job that the workflow marks `continue-on-error: true` cannot fail the run: a red flake sweep only reports. Beside an
# infrastructure failure it is set aside like the fan-in, so it neither makes the failure real nor is rerun.
for sweep in "Sweep (part 2)" "full / nightly-sweep"; do
  infra_case "a_red_sweep_is_set_aside: $sweep" "$real_lost"
  jobs_json "gradle models 1:5001:failure" "$sweep:5002:failure" "Conclusion:5099:failure" >"$D/jobs.json"
  echo "$real_exit1" >"$D/annotations.5002.json"
  run_gate
  want_exit 0
  want_reruns 1
  want_output "job '$sweep' (5002): continue-on-error, it cannot fail the run; set aside"
  if grep -q "5002" "$D/reruns" 2>/dev/null; then fail "reran the sweep"; fi
  finish_case
done
# A red test job still blocks, with or without a red sweep beside it; so does a job that is only sometimes allowed to
# fail, or whose steps are.
for job in "Tail" "maybe" "full / unit" "Sweep"; do
  infra_case "a_red_test_job_still_blocks: $job" "$real_exit1"
  jobs_json "$job:5001:failure" "Sweep (part 2):5002:failure" "Conclusion:5099:failure" >"$D/jobs.json"
  run_gate
  want_exit 1
  want_reruns 0
  want_output "job '$job' (5001): concluded 'failure' with no runner-loss or time-limit annotation: a real failure"
  finish_case
done

# A fan-in whose name is an expression is known by its literals.
infra_case fan_in_named_by_an_expression_is_set_aside "$real_lost"
fixture "$D/expr.yaml.json" "$dispatch_fail"
fixture "$D/expr.yaml.afterrerun.json" "$dispatch_pass"
fixture "$D/ci.yaml.json" "$dispatch_pass"
jobs_json "gradle models 1:5001:failure" "CI conclusion:5099:failure" >"$D/jobs.json"
run_gate RELEASE_GATE_WORKFLOWS="expr.yaml full.yaml"
want_exit 0
want_reruns 1
want_output "job 'CI conclusion' (5099): the fan-in job; set aside"
finish_case

infra_case lost_runner_with_a_red_sweep_is_rerun "$real_lost"
jobs_json "gradle models 1:5001:failure" "Sweep (part 1):5002:failure" >"$D/jobs.json"
run_gate
want_exit 0
want_reruns 1
want_dispatches 0
finish_case

infra_case shutdown_signal_is_rerun "$shutdown"
run_gate
want_exit 0
want_reruns 1
finish_case

infra_case step_level_operation_canceled_is_a_real_failure "$step_canceled"
run_gate
want_exit 1
want_reruns 0
want_output "no runner-loss or time-limit annotation: a real failure"
want_output "refusing to release $tag"
finish_case

infra_case a_failing_test_fails_at_once "$real_exit1"
run_gate
want_exit 1
want_reruns 0
finish_case

infra_case only_the_fan_in_failed_is_real "$real_exit1"
jobs_json "Conclusion:5099:failure" >"$D/jobs.json"
run_gate
want_exit 1
want_reruns 0
finish_case

infra_case one_real_failure_among_lost_runners_fails "$real_lost"
jobs_json "gradle models 1:5001:failure" "unit tests:5002:failure" "Conclusion:5099:failure" >"$D/jobs.json"
echo "$real_exit1" >"$D/annotations.5002.json"
run_gate
want_exit 1
want_reruns 0
finish_case

infra_case a_job_time_limit_is_retried_once "$time_limit"
run_gate
want_exit 0
want_reruns 1
want_output "exceeded its time limit: timeout"
finish_case

infra_case a_second_time_limit_is_real "$time_limit"
rm "$D/ci.yaml.afterrerun.json"
run_gate RELEASE_GATE_APPEAR_SECONDS=1
want_exit 1
want_reruns 1
want_output "already rerun 1 times"
finish_case

infra_case a_cancelled_job_in_a_failed_run_is_rerun "[]"
jobs_json "integration_android:5003:cancelled" "Conclusion:5099:failure" >"$D/jobs.json"
echo "[]" >"$D/annotations.5003.json"
run_gate
want_exit 0
want_reruns 1
want_output "cancelled while the run was not: infrastructure"
finish_case

start_case a_cancelled_run_is_a_person_and_is_not_rerun
fixture "$D/ci.yaml.json" "$(mkrun 24 workflow_dispatch "$tag" "$sha" completed cancelled)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
jobs_json "integration_android:5003:cancelled" >"$D/jobs.json"
run_gate
want_exit 1
want_reruns 0
want_output "the run is cancelled and the job shows no runner loss or time limit: a cancel by a person"
finish_case

# Run 47615025930: the run concluded `cancelled` because job 145973582602 hit its 30 minute limit (annotation recorded),
# and its Conclusion job (145982597734) failed. The guard against turning job-limit hangs into "a person cancelled".
start_case recorded_time_limit_in_a_cancelled_run_is_retried_once
fixture "$D/ci.yaml.json" "$(mkrun 25 workflow_dispatch "$tag" "$sha" completed cancelled)"
fixture "$D/ci.yaml.afterrerun.json" "$dispatch_pass"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
jobs_json "E2E Linux Android (integration_android):145973582602:cancelled" "Conclusion:145982597734:failure" >"$D/jobs.json"
echo "$time_limit" >"$D/annotations.145973582602.json"
echo "$real_exit1" >"$D/annotations.145982597734.json"
run_gate
want_exit 0
want_reruns 1
want_output "job 'E2E Linux Android (integration_android)' (145973582602): exceeded its time limit: timeout"
finish_case

start_case shutdown_signal_in_a_run_a_person_cancelled_is_not_rerun
fixture "$D/ci.yaml.json" "$(mkrun 26 workflow_dispatch "$tag" "$sha" completed cancelled)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
jobs_json "build:5004:cancelled" >"$D/jobs.json"
echo "$shutdown" >"$D/annotations.5004.json"
run_gate
want_exit 1
want_reruns 0
want_output "a cancel by a person, not infrastructure"
finish_case

start_case the_fan_in_of_a_called_workflow_is_set_aside
fixture "$D/ci.yaml.json" "$dispatch_fail"
fixture "$D/ci.yaml.afterrerun.json" "$dispatch_pass"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)"
jobs_json "gradle models 1:5001:failure" "full / Conclusion:5098:failure" "Conclusion:5099:failure" >"$D/jobs.json"
echo "$real_lost" >"$D/annotations.5001.json"
echo "$real_exit1" >"$D/annotations.5098.json"
echo "$real_exit1" >"$D/annotations.5099.json"
run_gate
want_exit 0
want_reruns 1
want_output "job 'full / Conclusion' (5098): the fan-in job; set aside"
want_output "job 'Conclusion' (5099): the fan-in job; set aside"
finish_case

infra_case a_second_lost_runner_is_not_rerun "$real_lost"
rm "$D/ci.yaml.afterrerun.json"
run_gate RELEASE_GATE_APPEAR_SECONDS=1
want_exit 1
want_reruns 1
want_output "already rerun 1 times"
finish_case

infra_case no_rerun_when_the_deadline_is_too_close "$real_lost"
run_gate RELEASE_GATE_RETRY_MIN_MINUTES=100000
want_exit 1
want_reruns 0
want_output "minutes left before the deadline"
finish_case

infra_case dry_run_says_the_decision_and_reruns_nothing "$real_lost"
RC=0
cd "$PWD"
env PATH="$work/bin:$PATH" FAKE_GH_DIR="$D" GH_TOKEN=test REPO=example/repo RELEASE_GATE_POLL_SECONDS=0 \
  RELEASE_GATE_WORKFLOWS="ci.yaml full.yaml" bash "$gate" --dry-run "$tag" "$sha" >"$D/out" 2>&1 || RC=$?
want_exit 0
want_reruns 0
want_dispatches 0
want_output "dry-run: ci.yaml: would run 'gh run rerun 22 --failed' (failed job ids to rerun: 5001;"
finish_case

start_case dry_run_without_a_cold_run_says_so_and_dispatches_nothing
fixture "$D/ci.yaml.json" "$(mkrun 31 push main "$sha" completed success)"
run_gate RELEASE_GATE_DRY_RUN=1
want_exit 0
want_dispatches 0
want_output "dry-run: ci.yaml: no cold run of 111111111111 to judge; would dispatch one on $tag"
want_output "dry-run: full.yaml: no cold run"
if grep -q "passed for" "$D/out"; then fail "says passed"; fi
finish_case

# --- Mac mini partial runs (issue 1670) ---------------------------------------------------------------------------
# A partial run titled "Flutter Full (partial: <legs> for <run id>-<attempt>)" is never a proof, but for Flutter
# releases its failure must stop the release.
mac_title="Flutter Full (partial: ios_pods,hello_world for 99-1)"
mac_title_2="Flutter Full (partial: toolchains for 100-1)"

start_case mac_partial_failure_refuses
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 71 workflow_dispatch main "$sha" completed failure "$mac_title")"
run_gate
want_exit 1
want_dispatches 0
want_output "Mac mini partial run https://github.com/example/repo/actions/runs/71 concluded 'failure'; refusing to release $tag"
want_output "gh run rerun 71 --failed"
finish_case

start_case mac_partial_failure_refuses_without_dispatching
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 71 workflow_dispatch main "$sha" completed failure "$mac_title")"
run_gate
want_exit 1
want_dispatches 0
want_output "Mac mini partial run https://github.com/example/repo/actions/runs/71 concluded 'failure'; refusing to release $tag"
finish_case

start_case mac_partial_success_passes
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 72 workflow_dispatch main "$sha" completed success "$mac_title")"
run_gate
want_exit 0
want_dispatches 0
want_output "Mac mini partial run passed: https://github.com/example/repo/actions/runs/72"
finish_case

start_case mac_partial_success_is_still_no_proof
mac_ok="$(mkrun 72 workflow_dispatch main "$sha" completed success "$mac_title")"
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$mac_ok"
fixture "$D/full.yaml.dispatched.json" "$mac_ok" "$dispatch_pass"
run_gate
want_exit 0
want_dispatches 1
want_dispatch "run full.yaml --repo example/repo --ref refs/tags/$tag -f uncached=true"
want_output "Mac mini partial run passed: https://github.com/example/repo/actions/runs/72"
finish_case

start_case mac_partial_running_then_success
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 73 workflow_dispatch main "$sha" in_progress "" "$mac_title")"
fixture "$D/full.yaml.at2.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 73 workflow_dispatch main "$sha" completed success "$mac_title")"
echo '{"jobs":[{"name":"macOS core (ios_pods)","status":"in_progress"}]}' >"$D/jobs.json"
run_gate
want_exit 0
want_dispatches 0
want_output "waiting for Mac mini partial run https://github.com/example/repo/actions/runs/73 on this commit"
want_output "run 73: 0 jobs done, 1 running, 0 queued"
want_output "Mac mini partial run passed: https://github.com/example/repo/actions/runs/73"
finish_case

start_case mac_partial_running_then_failure
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 74 workflow_dispatch main "$sha" queued "" "$mac_title")"
fixture "$D/full.yaml.at2.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 74 workflow_dispatch main "$sha" completed failure "$mac_title")"
run_gate
want_exit 1
want_dispatches 0
want_output "waiting for Mac mini partial run https://github.com/example/repo/actions/runs/74 on this commit"
want_output "concluded 'failure'; refusing to release $tag"
want_output "gh run rerun 74 --failed"
finish_case

start_case mac_partial_none_passes
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 75 workflow_dispatch main "$sha" completed failure "Flutter Full (partial: toolchains)")"
run_gate
want_exit 0
want_dispatches 0
want_output "the Mac mini did not run on this commit"
finish_case

start_case mac_partial_cancelled_counts_as_none
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 76 workflow_dispatch main "$sha" completed cancelled "$mac_title")"
run_gate
want_exit 0
want_dispatches 0
want_output "was cancelled; counting as none (the Mac mini did not run on this commit)"
finish_case

start_case mac_partial_older_failure_newer_success_passes
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 71 workflow_dispatch main "$sha" completed failure "$mac_title")" \
  "$(mkrun 77 workflow_dispatch main "$sha" completed success "$mac_title_2")"
run_gate
want_exit 0
want_dispatches 0
want_output "Mac mini partial run passed: https://github.com/example/repo/actions/runs/77"
finish_case

start_case mac_partial_running_does_not_hold_up_the_cold_run
mac_ok="$(mkrun 72 workflow_dispatch main "$sha" completed success "$mac_title")"
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 72 workflow_dispatch main "$sha" in_progress "" "$mac_title")"
fixture "$D/full.yaml.dispatched.json" "$mac_ok" \
  "$(mkrun 41 workflow_dispatch "$tag" "$sha" completed success)"
run_gate
want_exit 0
want_dispatches 1
want_output "waiting for Mac mini partial run https://github.com/example/repo/actions/runs/72"
want_output "Mac mini partial run passed: https://github.com/example/repo/actions/runs/72"
finish_case

start_case mac_partial_older_failure_newer_cancelled_refuses
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 71 workflow_dispatch main "$sha" completed failure "$mac_title")" \
  "$(mkrun 78 workflow_dispatch main "$sha" completed cancelled "$mac_title_2")"
run_gate
want_exit 1
want_dispatches 0
want_output "runs/71 concluded 'failure'; refusing to release $tag"
finish_case

start_case mac_partial_other_sha_ignored
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 71 workflow_dispatch main "$other" completed failure "$mac_title")"
run_gate
want_exit 0
want_dispatches 0
want_output "the Mac mini did not run on this commit"
finish_case

start_case mac_partial_push_event_ignored
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 71 push main "$sha" completed failure "$mac_title")"
run_gate
want_exit 0
want_dispatches 0
want_output "the Mac mini did not run on this commit"
finish_case

start_case mac_partial_rerun_in_place_passes
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 71 workflow_dispatch main "$sha" completed failure "$mac_title")"
run_gate
want_exit 1
# The rerun changes the same run's status in place; the next gate run judges the new status at every poll.
rm -f "$D/full.yaml.calls"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 71 workflow_dispatch main "$sha" in_progress "" "$mac_title")"
fixture "$D/full.yaml.at2.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 71 workflow_dispatch main "$sha" completed success "$mac_title")"
run_gate
want_exit 0
want_dispatches 0
want_output "Mac mini partial run passed: https://github.com/example/repo/actions/runs/71"
finish_case

start_case mac_partial_running_times_out
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 79 workflow_dispatch main "$sha" in_progress "" "$mac_title")"
run_gate RELEASE_GATE_DEADLINE_MINUTES=0
want_exit 1
want_dispatches 0
want_output "timed out waiting for"
finish_case

start_case mac_partial_dry_run_failure
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 71 workflow_dispatch main "$sha" completed failure "$mac_title")"
RC=0
env PATH="$work/bin:$PATH" FAKE_GH_DIR="$D" GH_TOKEN=test REPO=example/repo RELEASE_GATE_POLL_SECONDS=0 \
  RELEASE_GATE_WORKFLOWS="ci.yaml full.yaml" bash "$gate" --dry-run "$tag" "$sha" >"$D/out" 2>&1 || RC=$?
want_exit 0
want_reruns 0
want_dispatches 0
want_output "dry-run: full.yaml: Mac mini partial run https://github.com/example/repo/actions/runs/71 concluded 'failure'; would refuse to release $tag"
want_output "gh run rerun 71 --failed"
finish_case

start_case mac_partial_dry_run_running
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 73 workflow_dispatch main "$sha" in_progress "" "$mac_title")"
RC=0
env PATH="$work/bin:$PATH" FAKE_GH_DIR="$D" GH_TOKEN=test REPO=example/repo RELEASE_GATE_POLL_SECONDS=0 \
  RELEASE_GATE_WORKFLOWS="ci.yaml full.yaml" bash "$gate" --dry-run "$tag" "$sha" >"$D/out" 2>&1 || RC=$?
want_exit 0
want_reruns 0
want_dispatches 0
want_output "dry-run: full.yaml: Mac mini partial run https://github.com/example/repo/actions/runs/73 is 'in_progress'; would wait for it"
finish_case

start_case mac_partial_dry_run_none_without_cold_run
run_gate RELEASE_GATE_DRY_RUN=1
want_exit 0
want_dispatches 0
want_output "the Mac mini did not run on this commit"
want_output "dry-run: full.yaml: no cold run of 111111111111 to judge; would dispatch one on $tag"
finish_case

start_case mac_partial_default_flutter_full_workflow
fixture "$D/flutter-ci.yaml.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/flutter-full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 80 workflow_dispatch main "$sha" completed failure "$mac_title")"
run_gate RELEASE_GATE_WORKFLOWS=
want_exit 1
want_dispatches 0
want_output "Mac mini partial run https://github.com/example/repo/actions/runs/80 concluded 'failure'; refusing to release $tag"
finish_case

start_case mac_partial_checked_while_cold_passed_and_ci_runs
fixture "$D/ci.yaml.json" "$(mkrun 11 schedule main "$sha" in_progress "")"
fixture "$D/ci.yaml.at2.json" "$(mkrun 11 schedule main "$sha" completed success)"
fixture "$D/full.yaml.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 81 workflow_dispatch main "$sha" in_progress "" "$mac_title")"
fixture "$D/full.yaml.at2.json" "$(mkrun 12 schedule main "$sha" completed success)" \
  "$(mkrun 81 workflow_dispatch main "$sha" completed failure "$mac_title")"
run_gate
want_exit 1
want_dispatches 0
want_output "Mac mini partial run https://github.com/example/repo/actions/runs/81 concluded 'failure'; refusing to release $tag"
finish_case

echo "release_gate_test: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
