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

# Fake gh: the runs of flutter-full.yaml with status BUSY_STATUS are run 7, whose one waiting job has the label BUSY_LABEL.
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
case "$2" in
  */actions/workflows/flutter-full.yaml/runs?status="$BUSY_STATUS"*) echo 7 ;;
  */actions/workflows/*) ;;
  */actions/runs/7/jobs*) jq "$4" <<<"{\"jobs\": [{\"status\": \"completed\", \"labels\": [\"ai-rules-mac\"]}, {\"status\": \"in_progress\", \"labels\": [\"$BUSY_LABEL\"]}]}" ;;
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
expect "an old heartbeat" '"macos-26"' HEARTBEAT=1
expect "no heartbeat" '"macos-26"' HEARTBEAT=
expect "not for this caller" '"macos-26"' SELF_HOSTED=false
expect "no macOS" '"ubuntu-latest"' MACOS=false

echo "runner_route_test: $PASS passed, $FAILS failed"
[ "$FAILS" = 0 ]
