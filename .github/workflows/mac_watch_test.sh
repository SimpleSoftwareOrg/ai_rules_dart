#!/usr/bin/env bash
# Tests mac_watch.sh against a fake `gh` on PATH. Offline, under a minute.
set -o errexit -o nounset -o pipefail
export LC_ALL=C

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work"' EXIT
PASS=0
FAILS=0
mkdir -p "$work/bin"

# Fake gh: every call is one line in calls; the answers are data/title, data/sha, data/status and data/jobs.<n> for the
# n-th look at the jobs (the last one stays). data/fail-<word> makes the calls with that word fail.
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
set -o errexit -o nounset -o pipefail
d="$FAKE_DATA"
echo "$*" >>"$d/calls"
for f in "$d"/fail-*; do
  [ -e "$f" ] || continue
  case "$*" in *"${f##*/fail-}"*) echo "gh: boom"; exit 1 ;; esac
done
jq_expr=""
all="$*"
while [ "$#" -gt 0 ]; do case "$1" in --jq) jq_expr="$2"; shift 2 ;; *) shift ;; esac; done
case "$all" in
  "workflow run"*) ;;
  *"/cancel"*) touch "$d/cancelled" ;;
  *"event=workflow_dispatch"*)
    jq -n --arg t "$(cat "$d/title")" --arg s "$(cat "$d/sha")" '{workflow_runs: [{id: 6, head_sha: "x", display_title: "Flutter Full (partial: a for 1-1)"}, {id: 7, head_sha: $s, display_title: $t}]}' | jq -r "$jq_expr" ;;
  *"/jobs"*)
    n=$(($(cat "$d/looks" 2>/dev/null || echo 0) + 1)); echo "$n" >"$d/looks"
    while [ ! -f "$d/jobs.$n" ]; do n=$((n - 1)); done
    jq -r "$jq_expr" "$d/jobs.$n" ;;
  *) status="$(cat "$d/status")"; [ ! -f "$d/jobs.$(($(cat "$d/looks" 2>/dev/null || echo 0) + 2))" ] || status=in_progress
    jq -n --arg s "$status" '{status: $s}' | jq -r "$jq_expr" ;;
esac
FAKE
chmod +x "$work/bin/gh"

ready='{"name": "Ready", "conclusion": "success"}'
job() { # <leg> <status> <conclusion> <steps after the ready one> [<seconds ago it started>]
  local start
  start="$(jq -nr --argjson ago "${5:-0}" 'now - $ago | floor | todateiso8601')"
  jq -nc --arg n "macOS core ($1)" --arg s "$2" --arg c "$3" --arg t "$start" --argjson steps "$4" \
    '{name: $n, status: $s, conclusion: (if $c == "" then null else $c end), started_at: $t, html_url: "https://x/\($n)", steps: $steps}'
}
answer() { jq -sc '{jobs: ([{name: "macOS plan", status: "completed", conclusion: "success", steps: []}] + .)}'; }

new() {
  export FAKE_DATA="$work/data"
  rm -rf "$FAKE_DATA"
  mkdir -p "$FAKE_DATA"
  echo "Flutter Full (partial: a,b for 11-1)" >"$FAKE_DATA/title"
  echo abc >"$FAKE_DATA/sha"
  echo in_progress >"$FAKE_DATA/status"
}
expect() { # <case> <done, `name:conclusion` ...> <hosted names> <cancelled: yes|no>
  local out got
  out="$work/out"
  : >"$out"
  PATH="$work/bin:$PATH" GITHUB_OUTPUT="$out" GH_TOKEN=x REPO=o/r SHA=abc REF=main WORKFLOW=flutter-full.yaml PARENT=11-1 \
    MATRIX='{"include":[{"id":"a","name":"leg a","n":1},{"id":"b","name":"leg b","n":2}]}' JOB_PREFIX="macOS core (" READY_STEP=Ready \
    START_LIMIT=2 LEG_LIMIT=60 POLL=0.2 bash "$here/mac_watch.sh" >"$work/log" 2>&1 || echo "exit $?" >>"$out"
  got="$(sed -n 's/^done=//p' "$out" | jq -r '[.include[] | "\(.name | ltrimstr("leg ")):\(.conclusion)"] | join(" ")')"
  got="$got|$(sed -n 's/^hosted=//p' "$out" | jq -r '[.include[] | select(.n) | .name | ltrimstr("leg ")] | join(" ")')"
  got="$got|$([ -f "$FAKE_DATA/cancelled" ] && echo yes || echo no)|$(grep -c '^exit' "$out" || true)"
  if [ "$got" = "$2|$3|$4|0" ]; then PASS=$((PASS + 1)); else
    FAILS=$((FAILS + 1))
    echo "FAIL $1: got $got, want $2|$3|$4|0"
    sed 's/^/    /' "$work/log"
  fi
}
own_ok="[$ready, {\"name\": \"t\", \"conclusion\": \"success\"}]"
own_bad="[$ready, {\"name\": \"t\", \"conclusion\": \"failure\"}]"

new; { job "leg a" completed success "$own_ok"; job "leg b" completed success "$own_ok"; } | answer >"$FAKE_DATA/jobs.1"; echo completed >"$FAKE_DATA/status"
expect "both pass" "a:success b:success" "" no

new; { job "leg a" completed failure "$own_bad"; job "leg b" completed success "$own_ok"; } | answer >"$FAKE_DATA/jobs.1"; echo completed >"$FAKE_DATA/status"
expect "a test that fails there stays red" "a:failure b:success" "" no

new; { job "leg a" completed failure '[{"name": "checkout", "conclusion": "failure"}]'; job "leg b" completed failure "[$ready, {\"name\": \"t\", \"conclusion\": null}]"; } | answer >"$FAKE_DATA/jobs.1"; echo completed >"$FAKE_DATA/status"
expect "no checkout, and a lost runner" "" "a b" no

new; { job "leg a" completed success "$own_ok"; job "leg b" completed cancelled "$own_bad"; } | answer >"$FAKE_DATA/jobs.1"; echo completed >"$FAKE_DATA/status"
expect "a cancelled leg" "a:success" "b" no

new; { job "leg a" queued "" '[]'; job "leg b" queued "" '[]'; } | answer >"$FAKE_DATA/jobs.1"
expect "the Mac is off" "" "a b" yes

new; { job "leg a" in_progress "" "[$ready]" 90; job "leg b" queued "" '[]'; } | answer >"$FAKE_DATA/jobs.1"
expect "the Mac dies in a leg" "" "a b" yes

new; { job "leg a" in_progress "" "[$ready]" 5; job "leg b" queued "" '[]'; } | answer >"$FAKE_DATA/jobs.1"
{ job "leg a" completed success "$own_ok"; job "leg b" queued "" '[]'; } | answer >"$FAKE_DATA/jobs.2"
expect "the Mac dies between two legs" "a:success" "b" yes

new; { job "leg a" in_progress "" "[$ready]" 5; job "leg b" queued "" '[]'; } | answer >"$FAKE_DATA/jobs.1"
{ job "leg a" completed success "$own_ok"; job "leg b" in_progress "" "[$ready]" 5; } | answer >"$FAKE_DATA/jobs.2"
{ job "leg a" completed success "$own_ok"; job "leg b" completed success "$own_ok"; } | answer >"$FAKE_DATA/jobs.3"; echo completed >"$FAKE_DATA/status"
expect "one after another" "a:success b:success" "" no

# The newer commit's run has a passed and a failed leg: neither may stand for this commit.
new; { job "leg a" completed success "$own_ok"; job "leg b" completed failure "$own_bad"; } | answer >"$FAKE_DATA/jobs.1"
echo completed >"$FAKE_DATA/status"; echo other >"$FAKE_DATA/sha"
expect "main moved on" "" "a b" yes

# One API call a poll while a leg runs: the run's status only once all its jobs have ended.
new; { job "leg a" in_progress "" "[$ready]" 5; job "leg b" queued "" '[]'; } | answer >"$FAKE_DATA/jobs.1"
{ job "leg a" in_progress "" "[$ready]" 5; job "leg b" queued "" '[]'; } | answer >"$FAKE_DATA/jobs.2"
{ job "leg a" completed success "$own_ok"; job "leg b" completed success "$own_ok"; } | answer >"$FAKE_DATA/jobs.3"; echo completed >"$FAKE_DATA/status"
expect "one call a poll" "a:success b:success" "" no
if [ "$(grep -c -- '--jq .status' "$FAKE_DATA/calls")" = 1 ]; then PASS=$((PASS + 1)); else
  FAILS=$((FAILS + 1)); echo "FAIL one call a poll: $(grep -c -- '--jq .status' "$FAKE_DATA/calls") status calls"; fi

# The workflow polls at the default, and the default is slow enough for the token's limit.
if ! grep -q 'POLL:' "$here/flutter-full.yaml" && grep -qx 'POLL="${POLL:-45}"' "$here/mac_watch.sh"; then PASS=$((PASS + 1)); else
  FAILS=$((FAILS + 1)); echo "FAIL the poll: flutter-full.yaml sets POLL, or mac_watch.sh's default is not 45 s"; fi

new; answer </dev/null >"$FAKE_DATA/jobs.1"; touch "$FAKE_DATA/fail-workflow run"
expect "no dispatch" "" "a b" no

new; answer </dev/null >"$FAKE_DATA/jobs.1"; echo "Flutter Full (partial: a,b for 111-1)" >"$FAKE_DATA/title"
expect "the run of another parent" "" "a b" no

new; answer </dev/null >"$FAKE_DATA/jobs.1"; touch "$FAKE_DATA/fail-jobs"
expect "the API does not answer" "" "a b" yes

echo "mac_watch_test: $PASS passed, $FAILS failed"
[ "$FAILS" = 0 ]
