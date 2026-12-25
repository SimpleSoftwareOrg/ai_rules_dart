#!/usr/bin/env bash
# Release gate for a commit, run twice: before the tag is made (the job `proof` of the tag workflow, with the temporary
# tag cold/<module>-<sha> as <tag>, so that a red run costs no version number) and on the tag, where it finds those runs.
# Each of the module's CI and Full workflows must pass on the commit in a COLD run: one
# that ran every job of the release proof and restored no cache. Nothing else is a proof:
#   - a push to main restores caches and may skip jobs that passed on a pull request. Whoever can open a pull request
#     decides what is in its cache, so a green one can rest on an entry that a reverted commit left there;
#   - a pull request or a branch runs what its author wrote.
# A cold run is titled "<workflow> (cold)" by the workflow file itself (its `run-name`), and cold_runs accepts the title
# only on the tagged commit, whose files are on main, and only from a nightly or a dispatch. In this order:
#   a. a successful cold run is reused;
#   b. while a nightly on the commit is in progress, the gate waits for it;
#   c. otherwise the newest cold dispatch on the tag, on the commit's temporary tag or on main; when there is none, the
#      gate dispatches one on the tag (`uncached=true`).
# A failed run whose failed jobs are all infrastructure (a lost runner) is rerun, see classify_failed_jobs.
# Every poll judges the run's current status, so a rerun of failed jobs can
# turn a failed run into a pass. Exits 0 only when both workflows passed. While it
# waits for a run it prints the run's job states (how many queued, running,
# done, and which are queued), so a long wait shows where it is stuck.
#
# A partial run ("Flutter Full (partial: ...)") is never a proof. For Flutter releases only, the gate also checks the
# newest workflow_dispatch partial run of Flutter Full on the exact commit with " for " in its title (the self-hosted Mac
# mini run started by mac_watch.sh): failure refuses the release, running or queued waits inside the deadline, success
# passes, and none or only cancelled ones is logged as not having run on this commit.
#
# Usage: release_gate.sh [--dry-run] <tag> <sha>
#   --dry-run makes every read call and says what the gate would do (which job ids it would rerun, that a failure is
#   real, or what it would do about the Mac mini partial run) without rerunning or dispatching anything; it stops after
#   saying so.
# Env: GH_TOKEN (for gh) and REPO (owner/name). Tests shorten the waits with:
#   RELEASE_GATE_POLL_SECONDS     (default 60)
#   RELEASE_GATE_DEADLINE_MINUTES (default 350)
#   RELEASE_GATE_APPEAR_SECONDS   (default 300: how long a new dispatch may take
#                                  to show up in the run list)
#   RELEASE_GATE_MAX_RETRIES      (default 1: reruns of failed jobs per workflow after an infrastructure failure)
#   RELEASE_GATE_RETRY_MIN_MINUTES (default 30: no rerun when fewer minutes are left before the deadline)
set -o errexit -o nounset -o pipefail

# The module's CI and Full workflow files: this repository holds both modules,
# so the names carry the module's prefix. A test names its own through
# RELEASE_GATE_WORKFLOWS (space separated).
read -r -a workflows <<<"${RELEASE_GATE_WORKFLOWS:-flutter-ci.yaml flutter-full.yaml}"
# A dispatch of the CI workflow with its `full` input set carries the Full
# workflow's jobs as `full / ...` jobs of that one run. Such a run is judged
# as a CI run (its conclusion includes them, as the workflow's `conclusion` job
# lists `full`); it is not a Full proof, which is a run of the Full workflow.

if [ "${1:-}" = "--dry-run" ]; then
  RELEASE_GATE_DRY_RUN=1
  shift
fi
if [ "$#" -ne 2 ]; then
  echo "usage: release_gate.sh [--dry-run] <tag> <sha>" >&2
  exit 2
fi
tag="$1"
sha="$2"
: "${GH_TOKEN:?release_gate: GH_TOKEN is required}"
: "${REPO:?release_gate: REPO is required}"
poll_seconds="${RELEASE_GATE_POLL_SECONDS:-60}"
appear_seconds="${RELEASE_GATE_APPEAR_SECONDS:-300}"
deadline=$(( $(date +%s) + ${RELEASE_GATE_DEADLINE_MINUTES:-350} * 60 ))

# list_runs <workflow>: up to 50 runs of the workflow on the tagged sha, as a JSON array.
list_runs() {
  gh run list --repo "$REPO" --workflow "$1" --commit "$sha" --limit 50 \
    --json databaseId,createdAt,status,conclusion,event,headBranch,headSha,url,displayTitle
}

# cold_runs <runs json>: the workflow's cold runs on the tagged sha that count, as a JSON array: nightlies, and
# dispatches on main, on the tag or on the temporary tag of this commit (a tag is reported bare or as a full ref). Every
# cold-run reader below works on this list, so a run that is not cold, that ran only some legs ("Flutter Full (partial: ...)")
# or that belongs to another commit or branch is never a proof.
cold_runs() {
  jq -c --arg tag "$tag" --arg sha "$sha" '[.[]
    | select(.headSha == $sha and ((.displayTitle // "") | test("^(Dart|Flutter) (CI|Full) [(]cold[)]$")))
    | select((.event == "schedule" and .headBranch == "main")
        or (.event == "workflow_dispatch" and (.headBranch == "main"
          or (.headBranch | ltrimstr("refs/tags/") | . == $tag or . == "cold/rules_flutter-" + $sha))))]' <<<"$1"
}

# is_mac_wf <workflow>: whether the workflow starts the Mac mini's partial runs.
is_mac_wf() {
  case "$1" in
    flutter-full.yaml | full.yaml) return 0 ;;
    *) return 1 ;;
  esac
}

# mac_partial_runs <runs json>: workflow_dispatch partial runs on the exact sha whose title carries " for "
# ("Flutter Full (partial: <legs> for <run id>-<attempt>)"), started on the self-hosted Mac mini.
mac_partial_runs() {
  jq -c --arg sha "$sha" '[.[]
    | select(.headSha == $sha and .event == "workflow_dispatch"
        and ((.displayTitle // "") | startswith("Flutter Full (partial: ") and contains(" for ")))]' <<<"$1"
}

# newest <runs> <jq condition>: the newest of the runs that meets the condition, or empty.
newest() {
  jq -c "[.[] | select($2)] | sort_by(.createdAt) | last // empty" <<<"$1"
}

# summary <line>: appends to the job summary when there is one.
summary() {
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then echo "$1" >>"$GITHUB_STEP_SUMMARY"; fi
}

# describe_run <url>: one line on the run's jobs (counts by status and the waiting
# ones: queued for a runner, or pending in a concurrency group), so a long wait shows whether the run is stuck for a runner. Failing to
# read the jobs is said, not hidden, and never fails the gate.
describe_run() {
  local id="${1##*/}" jobs
  if ! jobs="$(gh run view "$id" --repo "$REPO" --json jobs 2>/dev/null)"; then
    echo "release_gate:   run $id: job states unavailable (gh run view failed)"
    return 0
  fi
  jq -r --arg id "$id" '
    .jobs as $j
    | ([$j[] | select(.status == "queued" or .status == "pending")] | map(.name)) as $q
    | "release_gate:   run \($id): \([$j[] | select(.status == "completed")] | length) jobs done, \([$j[] | select(.status == "in_progress")] | length) running, \($q | length) queued"
      + (if ($q | length) > 0 then " (queued: \($q | join(", ")))" else "" end)' <<<"$jobs"
}

# --- Infrastructure failures (REL-01) ---------------------------------------------------------------------------
# A required run that failed only because of infrastructure has its failed jobs rerun (`gh run rerun --failed`), at most
# RELEASE_GATE_MAX_RETRIES times per workflow (default 1), and only while at least RELEASE_GATE_RETRY_MIN_MINUTES
# (default 30) are left before the deadline: the job cap is 6 h, so a retry that cannot finish is not started.
# Every failed job of the run, except the workflow's fan-in job, is classified by its annotations:
#   - "lost communication with the server": the runner was lost, infrastructure, retried (up to the cap above); so is
#     "received a shutdown signal" when the run itself was not cancelled (a person's cancel leaves it too);
#   - "exceeded the maximum execution time" (a job-level time limit): a hang that is flaky more often than a code
#     failure; retried under the same cap;
#   - a job `cancelled` with none of those, in a run that is not itself `cancelled`: infrastructure (a run cancelled
#     as a whole is a person's cancel);
#   - anything else, a step-level "The operation was canceled." included: a real failure, and the gate fails at once.
# The fan-in job of a workflow (`conclusion`, named `Conclusion` in the Flutter workflows: "Fail if any job failed") fails
# whenever any other job does and says only "Process completed with exit code 1."; it is found by name in the
# workflow file and set aside, so it neither makes the failure real nor counts as the cause. A run whose only failed job
# is the fan-in is a real failure (nothing explains it). So is a job that the workflow file marks
# `continue-on-error: true`, such as the Dart flake sweeps: it cannot fail the run and only reports, so beside a lost
# runner it is neither the cause nor rerun.
max_retries="${RELEASE_GATE_MAX_RETRIES:-1}"
retry_min_minutes="${RELEASE_GATE_RETRY_MIN_MINUTES:-30}"
workflow_dir="${RELEASE_GATE_WORKFLOW_DIR:-}"
runner_lost_re='lost communication with the server'
shutdown_re='received a shutdown signal'
timeout_re='exceeded the maximum execution time'

# fan_in_names <workflow file name> [prefix] [depth]: the display names of the workflow's fan-in job (key `conclusion`), one
# per line, and those of the local reusable workflows it calls, prefixed the way GitHub names their jobs
# ("full / Conclusion": the caller job's name, then the called workflow's job). A name that is an expression gives the
# quoted literals it can yield, those after `&&` or `||` (Dart CI: 'Dart CI conclusion'); the key `conclusion` is always
# one.
fan_in_names() {
  local dir="$workflow_dir" file name caller called prefix="${2:-}" depth="${3:-0}"
  [ -n "$dir" ] || dir="$(git rev-parse --show-toplevel 2>/dev/null)/.github/workflows"
  file="$dir/$1"
  if [ ! -f "$file" ]; then
    echo "release_gate:   $1: no workflow file at $file; no fan-in job is set aside" >&2
    return 0
  fi
  name="$(awk '/^  conclusion:/ {in_job = 1; next} in_job && /^  [A-Za-z0-9_-]+:/ {in_job = 0} in_job && /^    name:/ {sub(/^    name: */, ""); gsub(/"/, ""); print; exit}' "$file")"
  case "$name" in
    *'${{'*) { grep -oE "(&&|[|][|]) *'[^']*'" <<<"$name" || true; } | sed "s/^[&|]* *'//; s/'$//" |
      while IFS= read -r literal; do echo "${prefix}${literal}"; done ;;
    ?*) echo "${prefix}${name}" ;;
  esac
  echo "${prefix}conclusion"
  [ "$depth" -lt 2 ] || return 0
  # callers: "<job display name>\t<called workflow file>" for every job that `uses:` a local workflow
  while IFS=$'\t' read -r caller called; do
    [ -n "$called" ] || continue
    fan_in_names "$called" "${prefix}${caller} / " "$((depth + 1))"
  done < <(awk '/^  [A-Za-z0-9_-]+:/ {key = $1; sub(/:$/, "", key); disp = key} /^    name:/ && key != "" {n = $0; sub(/^    name: */, "", n); gsub(/"/, "", n); disp = n} /^    uses: \.\/\.github\/workflows\// {u = $2; sub(/^\.\/\.github\/workflows\//, "", u); print disp "\t" u}' "$file")
}

# report_only_names <workflow file name> [prefix] [depth]: the display names of the jobs that the workflow file marks
# `continue-on-error: true` (not an expression), one per line, followed the same way into the local workflows it calls.
# A name with an expression (`flake-sweep (part ${{ matrix.part }})`) is a pattern: the expression matches anything, but
# a name that is nothing else matches no job.
report_only_names() {
  local dir="$workflow_dir" file caller called prefix="${2:-}" depth="${3:-0}"
  [ -n "$dir" ] || dir="$(git rev-parse --show-toplevel 2>/dev/null)/.github/workflows"
  file="$dir/$1"
  [ -f "$file" ] || return 0
  awk -v prefix="$prefix" '
    function done_job() { if (key != "" && coe) print prefix disp; key = ""; coe = 0 }
    /^jobs:/ {in_jobs = 1; next}
    /^[^ #]/ {done_job(); in_jobs = 0}
    !in_jobs {next}
    /^  [A-Za-z0-9_-]+:/ {done_job(); key = $1; sub(/:$/, "", key); disp = key; next}
    /^    name:/ {n = $0; sub(/^    name: */, "", n); gsub(/"/, "", n); disp = n}
    /^    continue-on-error: *true *$/ {coe = 1}
    END {done_job()}' "$file"
  [ "$depth" -lt 2 ] || return 0
  while IFS=$'\t' read -r caller called; do
    [ -n "$called" ] || continue
    report_only_names "$called" "${prefix}${caller} / " "$((depth + 1))"
  done < <(awk '/^  [A-Za-z0-9_-]+:/ {key = $1; sub(/:$/, "", key); disp = key} /^    name:/ && key != "" {n = $0; sub(/^    name: */, "", n); gsub(/"/, "", n); disp = n} /^    uses: \.\/\.github\/workflows\// {u = $2; sub(/^\.\/\.github\/workflows\//, "", u); print disp "\t" u}' "$file")
}

# named <job name> <names, one per line>: whether the job is one of them; `${{ ... }}` in a name matches anything.
named() {
  local name pattern
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    [ "$1" != "$name" ] || return 0
    case "$name" in
      *'${{'*'}}'*)
        pattern="$(sed 's/[][\\*?]/\\&/g; s/\$[{][{][^}]*[}][}]/*/g' <<<"$name")"
        [ -n "${pattern//\*/}" ] || continue
        # shellcheck disable=SC2053 # a pattern on purpose
        [[ "$1" != $pattern ]] || return 0
        ;;
    esac
  done <<<"$2"
  return 1
}

# classify_failed_jobs <run id> <run conclusion> <workflow>: 0 when the run's failed jobs (the fan-in set aside) are all
# infrastructure or timeouts; sets CLASS_KIND to `timeout` when one of them is a timeout, else `infra`. Says each decision
# on stdout, with the job ids it would rerun.
CLASS_KIND=infra
classify_failed_jobs() {
  local id="$1" run_conclusion="$2" wf="$3" jobs_json row job_id job_name job_conclusion annotations total=0 ok=0 fan_in
  local report_only
  CLASS_KIND=infra
  fan_in="$(fan_in_names "$wf")"
  report_only="$(report_only_names "$wf")"
  if ! jobs_json="$(gh run view "$id" --repo "$REPO" --json jobs)"; then
    echo "release_gate:   run $id: cannot read its jobs (gh run view failed); treating the failure as real"
    return 1
  fi
  while IFS= read -r row; do
    [ -n "$row" ] || continue
    job_id="$(jq -r .databaseId <<<"$row")"
    job_name="$(jq -r .name <<<"$row")"
    job_conclusion="$(jq -r .conclusion <<<"$row")"
    if grep -qxF -- "$job_name" <<<"$fan_in"; then
      echo "release_gate:   job '$job_name' ($job_id): the fan-in job; set aside"
      continue
    fi
    if named "$job_name" "$report_only"; then
      echo "release_gate:   job '$job_name' ($job_id): continue-on-error, it cannot fail the run; set aside"
      continue
    fi
    total=$((total + 1))
    if ! annotations="$(gh api "repos/$REPO/check-runs/$job_id/annotations" --paginate)"; then
      echo "release_gate:   job '$job_name' ($job_id): cannot read its annotations; treating it as a real failure"
      continue
    fi
    # Order matters. A job-level time limit and a lost runner are infrastructure even in a run that ended `cancelled`
    # (the real 47615025930 was cancelled by its time limit). A shutdown signal is what a person's cancel of a
    # self-hosted run leaves too, so it counts only when the run itself was not cancelled; so does a bare `cancelled` job.
    if jq -e --arg re "$timeout_re" 'any(.[]?; (.message // "") | test($re))' <<<"$annotations" >/dev/null; then
      echo "release_gate:   job '$job_name' ($job_id): exceeded its time limit: timeout"
      CLASS_KIND=timeout
      ok=$((ok + 1))
      RERUN_IDS="$RERUN_IDS $job_id"
    elif jq -e --arg re "$runner_lost_re" 'any(.[]?; (.message // "") | test($re))' <<<"$annotations" >/dev/null; then
      echo "release_gate:   job '$job_name' ($job_id): runner lost ('$(jq -r --arg re "$runner_lost_re" '[.[] | select((.message // "") | test($re)) | .message][0] | .[0:70]' <<<"$annotations")'): infrastructure"
      ok=$((ok + 1))
      RERUN_IDS="$RERUN_IDS $job_id"
    elif [ "$run_conclusion" = cancelled ]; then
      echo "release_gate:   job '$job_name' ($job_id): the run is cancelled and the job shows no runner loss or time limit: a cancel by a person, not infrastructure"
    elif jq -e --arg re "$shutdown_re" 'any(.[]?; (.message // "") | test($re))' <<<"$annotations" >/dev/null; then
      echo "release_gate:   job '$job_name' ($job_id): the runner received a shutdown signal in a run that is not cancelled: infrastructure"
      ok=$((ok + 1))
      RERUN_IDS="$RERUN_IDS $job_id"
    elif [ "$job_conclusion" = cancelled ]; then
      echo "release_gate:   job '$job_name' ($job_id): cancelled while the run was not: infrastructure"
      ok=$((ok + 1))
      RERUN_IDS="$RERUN_IDS $job_id"
    else
      echo "release_gate:   job '$job_name' ($job_id): concluded '$job_conclusion' with no runner-loss or time-limit annotation: a real failure"
    fi
  done < <(jq -c '.jobs[] | select(.conclusion == "failure" or .conclusion == "cancelled" or .conclusion == "timed_out")' <<<"$jobs_json")
  [ "$total" -gt 0 ] && [ "$ok" -eq "$total" ]
}

retries=()
rerun_url=()
rerun_until=()
RERUN_IDS=""
dry_run="${RELEASE_GATE_DRY_RUN:-0}"
dry_stop=0

# retry_infra <workflow index> <run url> <run conclusion>: 0 when the run's failure is infrastructure and its failed
# jobs were rerun (or a rerun asked a moment ago has not shown yet), 1 when the failure stands. With
# RELEASE_GATE_DRY_RUN=1 (`--dry-run`) every read call is made and the decision is printed, but nothing is rerun.
retry_infra() {
  local i="$1" url="$2" run_conclusion="$3" id now remaining
  id="${url##*/}"
  now="$(date +%s)"
  if [ "${rerun_url[i]:-}" = "$url" ] && [ "$now" -lt "${rerun_until[i]:-0}" ]; then
    echo "release_gate: ${workflows[$i]}: the rerun of $url was requested; waiting for it to start"
    return 0
  fi
  echo "release_gate: ${workflows[$i]}: run $url concluded '$run_conclusion'; looking at its failed jobs"
  if [ "${retries[i]:-0}" -ge "$max_retries" ]; then
    echo "release_gate: ${workflows[$i]}: already rerun ${retries[i]:-0} times (RELEASE_GATE_MAX_RETRIES=$max_retries); the failure stands"
    return 1
  fi
  RERUN_IDS=""
  classify_failed_jobs "$id" "$run_conclusion" "${workflows[$i]}" || { echo "release_gate: ${workflows[$i]}: the failure is real; no rerun"; return 1; }
  remaining=$(((deadline - now) / 60))
  if [ "$remaining" -lt "$retry_min_minutes" ]; then
    echo "release_gate: ${workflows[$i]}: only $remaining minutes left before the deadline (a rerun needs $retry_min_minutes); not rerunning"
    return 1
  fi
  if [ "$dry_run" = 1 ]; then
    echo "release_gate: dry-run: ${workflows[$i]}: would run 'gh run rerun $id --failed' (failed job ids to rerun:$RERUN_IDS; $CLASS_KIND; $remaining minutes left)"
    dry_stop=1
    return 0
  fi
  if ! gh run rerun "$id" --repo "$REPO" --failed; then
    echo "release_gate: ${workflows[$i]}: gh run rerun $id --failed failed; the failure stands"
    return 1
  fi
  retries[i]=$((${retries[i]:-0} + 1))
  rerun_url[i]="$url"
  rerun_until[i]=$((now + appear_seconds))
  echo "release_gate: ${workflows[$i]}: failed jobs are infrastructure ($CLASS_KIND:$RERUN_IDS); reran the failed jobs of $url (retry ${retries[i]} of $max_retries, $remaining minutes left)"
  summary "release gate: reran the failed jobs of $url after an infrastructure failure ($CLASS_KIND; retry ${retries[i]} of $max_retries)"
}

# check_mac_partial <workflow index> <runs json>: checks the newest Mac mini partial run on the exact commit.
# Returns 0 when done (none, cancelled, or success) and sets mac_done[i]=1. Returns 1 when still running/queued
# (sets mac_done[i]=0) or when --dry-run decided to stop after reporting a failure or wait. Exits 1 on failure.
check_mac_partial() {
  local i="$1" wf="${workflows[$1]}" partials mac_run status conclusion url id note
  partials="$(mac_partial_runs "$2")"
  # A cancelled run says nothing, so it does not hide an older failure.
  mac_run="$(newest "$partials" '.conclusion != "cancelled"')"
  [ -n "$mac_run" ] || mac_run="$(newest "$partials" 'true')"
  if [ -z "$mac_run" ]; then
    note="none"
    if [ "${mac_note[i]:-}" != "$note" ]; then
      echo "release_gate: $wf: the Mac mini did not run on this commit (${sha:0:12}); continuing"
      mac_note[i]="$note"
    fi
    mac_done[i]=1
    return 0
  fi
  status="$(jq -r .status <<<"$mac_run")"
  conclusion="$(jq -r '.conclusion // ""' <<<"$mac_run")"
  url="$(jq -r .url <<<"$mac_run")"
  id="${url##*/}"
  if [ "$status" != completed ]; then
    if [ "$dry_run" = 1 ]; then
      echo "release_gate: dry-run: $wf: Mac mini partial run $url is '$status'; would wait for it"
      describe_run "$url"
      dry_stop=1
      mac_done[i]=0
      return 1
    fi
    echo "release_gate: $wf: waiting for Mac mini partial run $url on this commit"
    describe_run "$url"
    mac_done[i]=0
    return 1
  fi
  if [ "$conclusion" = cancelled ]; then
    note="cancelled:$id"
    if [ "${mac_note[i]:-}" != "$note" ]; then
      echo "release_gate: $wf: Mac mini partial run $url was cancelled; counting as none (the Mac mini did not run on this commit)"
      mac_note[i]="$note"
    fi
    mac_done[i]=1
    return 0
  fi
  if [ "$conclusion" = success ]; then
    note="success:$id"
    if [ "${mac_note[i]:-}" != "$note" ]; then
      echo "release_gate: $wf: Mac mini partial run passed: $url"
      mac_note[i]="$note"
    fi
    mac_done[i]=1
    return 0
  fi
  if [ "$dry_run" = 1 ]; then
    echo "release_gate: dry-run: $wf: Mac mini partial run $url concluded '$conclusion'; would refuse to release $tag (read it; when the cause is outside the code, run 'gh run rerun $id --failed', wait until it is green, then run the gate again)"
    dry_stop=1
    mac_done[i]=0
    return 1
  fi
  echo "release_gate: $wf: Mac mini partial run $url concluded '$conclusion'; refusing to release $tag"
  echo "$mac_run" | jq .
  echo "release_gate: what to do: read run $id ($url). A partial run is never a proof, but its failure stops the release."
  echo "release_gate: when the cause is outside the code, run 'gh run rerun $id --failed', wait until it is green,"
  echo "release_gate: then run the gate again. After a failed test, fix it on main and release a newer commit."
  echo "::error title=Release gate::$wf: Mac mini partial run $url concluded '$conclusion'. Read it; if outside the code, gh run rerun $id --failed, wait, and run the gate again"
  summary "release gate: $wf: Mac mini partial run $url concluded '$conclusion'. Read it; if outside the code, gh run rerun $id --failed, wait, and run the gate again"
  exit 1
}

passed=()
dispatched_at=()
mac_done=()
mac_note=()
for wf in "${workflows[@]}"; do
  passed+=(0)
  dispatched_at+=("")
  if is_mac_wf "$wf"; then mac_done+=(0); else mac_done+=(1); fi
  mac_note+=("")
done

while true; do
  waiting=""
  for i in "${!workflows[@]}"; do
    wf="${workflows[$i]}"
    if [ "${passed[$i]}" = 1 ] && [ "${mac_done[$i]}" = 1 ]; then
      continue
    fi
    if ! raw_runs="$(list_runs "$wf")"; then
      echo "release_gate: $wf: listing runs failed; retrying"
      waiting="$waiting $wf"
      continue
    fi
    # The cold run below starts and is judged at the same time.
    if is_mac_wf "$wf" && ! check_mac_partial "$i" "$raw_runs"; then
      [ "$dry_run" = 0 ] || continue
      waiting="$waiting $wf(Mac-mini)"
    fi
    if [ "${passed[$i]}" = 1 ]; then
      continue
    fi
    runs="$(cold_runs "$raw_runs")"
    found="$(newest "$runs" '.conclusion == "success"')"
    if [ -n "$found" ]; then
      echo "release_gate: $wf: cold run passed: $(jq -r '"\(.event) \(.url)"' <<<"$found")"
      passed[i]=1
      continue
    fi
    busy="$(newest "$runs" '.event == "schedule" and .status != "completed"' | jq -r .url)"
    if [ -n "$busy" ]; then
      echo "release_gate: $wf: waiting for run $busy on this commit"
      describe_run "$busy"
      waiting="$waiting $wf"
      continue
    fi
    run="$(newest "$runs" '.event == "workflow_dispatch"')"
    if [ -z "$run" ]; then
      # A nightly on the sha whose failures are all infrastructure is rerun before a dispatch starts a second run.
      failed_nightly="$(newest "$runs" '.conclusion == "failure"' | jq -r .url)"
      if [ -z "${dispatched_at[i]}" ] && [ -n "$failed_nightly" ] && retry_infra "$i" "$failed_nightly" failure; then
        waiting="$waiting $wf"
        continue
      fi
      if [ "$dry_run" = 1 ] && [ -z "${dispatched_at[i]}" ]; then
        echo "release_gate: dry-run: $wf: no cold run of ${sha:0:12} to judge; would dispatch one on $tag"
        dry_stop=1
        continue
      fi
      if [ -z "${dispatched_at[i]}" ]; then
        # The full name: a branch may have the same short one.
        gh workflow run "$wf" --repo "$REPO" --ref "refs/tags/$tag" -f uncached=true
        echo "release_gate: $wf: dispatched a cold run on $tag ($sha)"
        dispatched_at[i]="$(date +%s)"
      elif [ "$(date +%s)" -ge $(( dispatched_at[i] + appear_seconds )) ]; then
        echo "release_gate: $wf: the dispatched run did not appear within ${appear_seconds}s (a commit whose $wf does not title its cold runs cannot be released)"
        exit 1
      fi
      waiting="$waiting $wf"
      continue
    fi
    status="$(jq -r .status <<<"$run")"
    conclusion="$(jq -r '.conclusion // ""' <<<"$run")"
    url="$(jq -r .url <<<"$run")"
    if [ "$status" != completed ]; then
      waiting="$waiting $wf"
    elif retry_infra "$i" "$url" "$conclusion"; then
      waiting="$waiting $wf"
    else
      echo "release_gate: $wf: run $url concluded '$conclusion'; refusing to release $tag"
      echo "$runs" | jq .
      echo "release_gate: what to do: RELEASING.md, \"Manual recovery\". In short: after a failed test, fix it on main and release a"
      echo "release_gate: newer commit. After a cancel, or a cause outside the code: 'gh run rerun ${url##*/} --failed', wait until it is"
      echo "release_gate: green, then rerun the failed jobs of this run. No other run is started while that one is the newest."
      echo "::error title=Release gate::$wf: $url concluded '$conclusion'. RELEASING.md, Manual recovery, says what to do"
      summary "release gate: $wf: $url concluded '$conclusion'. RELEASING.md, \"Manual recovery\", says what to do"
      exit 1
    fi
  done
  if [ "$dry_stop" = 1 ]; then
    echo "release_gate: dry-run: stopping after the decision above; nothing was rerun or dispatched"
    exit 0
  fi
  if [ -z "$waiting" ]; then
    echo "release_gate: ${workflows[*]} passed for $tag ($sha)"
    exit 0
  fi
  if [ "$(date +%s)" -ge "$deadline" ]; then
    echo "release_gate: timed out waiting for:$waiting (tag $tag, $sha)"
    summary "release gate timed out for:$waiting (tag $tag, $sha); see the job log for the awaited runs' job states"
    exit 1
  fi
  echo "release_gate: waiting for:$waiting ..."
  sleep "$poll_seconds"
done
