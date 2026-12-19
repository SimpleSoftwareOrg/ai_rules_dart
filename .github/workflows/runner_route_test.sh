#!/usr/bin/env bash
# Tests the step of runner-route.yaml, as written there, against a fake `gh` on PATH. Offline, seconds.
set -o errexit -o nounset -o pipefail
export LC_ALL=C

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
# The step's script: from `run: |` to the end of the file, without its indent.
awk 'on {sub(/^          /, ""); print} /^        run: \|$/ {on = 1}' "$here/runner-route.yaml" >"$work/step.sh"
[ -s "$work/step.sh" ] || { echo "runner_route_test: no step found in runner-route.yaml"; exit 1; }

# Fake gh: the runs of BUSY_WF (flutter-full.yaml) with status BUSY_STATUS are BUSY_RUNS (7); each has one finished
# job on the Mac and BUSY_JOBS (1) waiting jobs with the label BUSY_LABEL.
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
case "$2" in
  */actions/workflows/"${BUSY_WF:-flutter-full.yaml}"/runs?status="$BUSY_STATUS"*) printf '%s\n' ${BUSY_RUNS:-7} ;;
  */actions/workflows/*) ;;
  */actions/runs/[0-9]*/jobs*)
    jobs='{"status": "completed", "labels": ["ai-rules-mac"]}'
    for _ in $(seq 1 "${BUSY_JOBS:-1}"); do jobs="$jobs, {\"status\": \"in_progress\", \"labels\": [\"$BUSY_LABEL\"]}"; done
    jq "$4" <<<"{\"jobs\": [$jobs]}" ;;
  *) echo '{"message": "Not Found"}'; exit 1 ;;
esac
FAKE
chmod +x "$work/bin/gh"

PASS=0
FAILS=0
mac='["self-hosted","macOS","ARM64","ai-rules-mac"]'
expect() { # <case> <runs_on> [VAR=value ...]
  local name="$1" want="$2" got
  shift 2
  : >"$work/out"
  env PATH="$work/bin:$PATH" GITHUB_OUTPUT="$work/out" GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=1 MACOS=true SELF_HOSTED=true MAX_AGE=300 \
    EVENT_NAME=push REF=refs/heads/main WORKFLOW_REF=o/r/.github/workflows/x.yaml@refs/heads/main HEAD_REF= BASE_REF= HEAD_REPO= \
    ACTOR=stranger ACTOR_ID=1 TRIGGERING_ACTOR=stranger SENDER_ID=1 ACTORS="Mivr:19507580 mayaganeva:91487174" \
    HOSTED=macos-26 WHEN_BUSY=hosted HEARTBEAT="$(date +%s)" BUSY_STATUS=none BUSY_LABEL=ai-rules-mac "$@" bash -e "$work/step.sh" >"$work/log" 2>&1 || true
  got="$(sed -n 's/^runs_on=//p' "$work/out")"
  if [ "$got" = "$want" ]; then PASS=$((PASS + 1)); else
    FAILS=$((FAILS + 1))
    echo "FAIL $name: got $got, want $want"
    sed 's/^/    /' "$work/log"
  fi
}
expect "the Mac mini is free" "$mac"
for status in in_progress queued pending; do
  expect "taken by a run that is $status" '"macos-26"' BUSY_STATUS="$status"
  expect "a run that is $status, on other runners" "$mac" BUSY_STATUS="$status" BUSY_LABEL=macos-26
  expect "taken by a run that is $status, and the caller waits" "$mac" BUSY_STATUS="$status" WHEN_BUSY=wait
done
# A Full run waits behind other Full runs (up to MAX_QUEUED of their jobs), never behind an agent run.
ff=(WORKFLOW_REF=o/r/.github/workflows/flutter-full.yaml@refs/heads/main)
df=(WORKFLOW_REF=o/r/.github/workflows/dart-full.yaml@refs/heads/main)
for status in in_progress queued pending; do
  expect "flutter-full behind a flutter-full run that is $status" "$mac" "${ff[@]}" BUSY_STATUS="$status"
  expect "dart-full behind a flutter-full run that is $status" "$mac" "${df[@]}" BUSY_STATUS="$status" BUSY_JOBS=6
  expect "flutter-full behind a dart-full run that is $status" "$mac" "${ff[@]}" BUSY_STATUS="$status" BUSY_WF=dart-full.yaml
  expect "flutter-full behind an agent run that is $status" '"macos-26"' "${ff[@]}" BUSY_STATUS="$status" BUSY_WF=agent-run.yaml
  expect "another caller behind a dart-full run that is $status" '"macos-26"' BUSY_STATUS="$status" BUSY_WF=dart-full.yaml
done
expect "flutter-full behind 11 jobs of Full runs" "$mac" "${ff[@]}" BUSY_STATUS=queued BUSY_JOBS=11
grep -q 'this run waits behind them' "$work/log" || { FAILS=$((FAILS + 1)); echo "FAIL the log does not say the run waits"; }
expect "flutter-full behind 12 jobs of Full runs" '"macos-26"' "${ff[@]}" BUSY_STATUS=queued BUSY_JOBS=12
expect "flutter-full behind two runs of 6 jobs" '"macos-26"' "${ff[@]}" BUSY_STATUS=queued BUSY_JOBS=6 BUSY_RUNS="7 8"
expect "flutter-full behind two runs of 5 jobs" "$mac" "${ff[@]}" BUSY_STATUS=queued BUSY_JOBS=5 BUSY_RUNS="7 8"
expect "flutter-full, a Full run's jobs on hosted runners" "$mac" "${ff[@]}" BUSY_STATUS=queued BUSY_JOBS=20 BUSY_LABEL=macos-26
expect "flutter-full and its own run" "$mac" "${ff[@]}" BUSY_STATUS=queued BUSY_JOBS=20 BUSY_RUNS=1
expect "a Full run named only in the ref's branch" '"macos-26"' WORKFLOW_REF=o/r/.github/workflows/x.yaml@refs/heads/x/.github/workflows/flutter-full.yaml BUSY_STATUS=queued
expect "a Full run that does not wait" "$mac" "${ff[@]}" BUSY_STATUS=queued BUSY_JOBS=20 WHEN_BUSY=wait
expect "an old heartbeat" '"macos-26"' HEARTBEAT=1
expect "no heartbeat" '"macos-26"' HEARTBEAT=
expect "not for this caller" '"macos-26"' SELF_HOSTED=false
expect "no macOS" '"ubuntu-latest"' MACOS=false

# Who may take it: main's runs as before; listed people's branches and same-repository pull requests.
me=(ACTOR=Mivr ACTOR_ID=19507580 TRIGGERING_ACTOR=Mivr SENDER_ID=19507580)
br=(REF=refs/heads/feature WORKFLOW_REF=o/r/.github/workflows/x.yaml@refs/heads/feature)
pr=(EVENT_NAME=pull_request REF=refs/pull/12/merge WORKFLOW_REF=o/r/.github/workflows/x.yaml@refs/pull/12/merge HEAD_REF=feature)
expect "main, pushed by anybody" "$mac"
expect "main, a schedule" "$mac" EVENT_NAME=schedule
expect "a branch push by a listed person" "$mac" "${br[@]}" "${me[@]}"
expect "a branch push by a stranger" '"macos-26"' "${br[@]}"
expect "a branch dispatch by a listed person" "$mac" "${br[@]}" "${me[@]}" EVENT_NAME=workflow_dispatch
expect "a branch dispatch by a stranger" '"macos-26"' "${br[@]}" EVENT_NAME=workflow_dispatch
expect "a listed login with another id" '"macos-26"' "${br[@]}" "${me[@]}" ACTOR_ID=1
expect "a listed person re-runs a stranger's push" '"macos-26"' "${br[@]}" TRIGGERING_ACTOR=Mivr
expect "a stranger re-runs a listed person's push" '"macos-26"' "${br[@]}" "${me[@]}" TRIGGERING_ACTOR=stranger
expect "a listed actor, a stranger as the event's sender" '"macos-26"' "${br[@]}" "${me[@]}" SENDER_ID=1
expect "no list" '"macos-26"' "${br[@]}" "${me[@]}" ACTORS=
expect "a list that is a glob" '"macos-26"' "${br[@]}" "${me[@]}" ACTORS='*'
expect "same-repo pull request by a listed person" "$mac" "${pr[@]}" "${me[@]}" HEAD_REPO=o/r
expect "same-repo pull request by a stranger" '"macos-26"' "${pr[@]}" HEAD_REPO=o/r
expect "fork pull request by a listed person" '"macos-26"' "${pr[@]}" "${me[@]}" HEAD_REPO=fork/r
expect "a tag by a listed person" '"macos-26"' "${me[@]}" REF=refs/tags/v1
expect "a workflow_run on a branch" '"macos-26"' "${br[@]}" "${me[@]}" EVENT_NAME=workflow_run
expect "an optlab branch by a listed person" '"macos-26"' "${me[@]}" REF=refs/heads/optlab/L1/x WORKFLOW_REF=o/r/.github/workflows/x.yaml@refs/heads/optlab/L1/x
expect "an optlab pull request by a listed person" '"macos-26"' "${pr[@]}" "${me[@]}" HEAD_REPO=o/r HEAD_REF=optlab/L1/x
expect "a pull request into an optlab branch by a listed person" '"macos-26"' "${pr[@]}" "${me[@]}" HEAD_REPO=o/r BASE_REF=optlab/L1/x
expect "optlab.yaml on main" '"macos-26"' WORKFLOW_REF=o/r/.github/workflows/optlab.yaml@refs/heads/main
expect "a dispatch on real-apps-gate by a listed person" '"macos-26"' "${me[@]}" EVENT_NAME=workflow_dispatch REF=refs/heads/real-apps-gate
expect "a pull request from real-apps-gate by a listed person" '"macos-26"' "${pr[@]}" "${me[@]}" HEAD_REPO=o/r HEAD_REF=real-apps-gate
expect "a pull request into real-apps-gate by a listed person" '"macos-26"' "${pr[@]}" "${me[@]}" HEAD_REPO=o/r BASE_REF=real-apps-gate

echo "runner_route_test: $PASS passed, $FAILS failed"
[ "$FAILS" = 0 ]
