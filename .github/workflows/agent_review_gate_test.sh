#!/usr/bin/env bash
# Tests the script of agent-review-gate.yaml, taken from the workflow as it stands, against a fake gh: a merge group
# passes only when every pull request in it has `Agent review` at success on its own head, set by the pipeline's
# identity or by github-actions[bot] from a run of a review workflow on main. Offline, seconds.
set -o errexit -o nounset -o pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
workflow="$here/agent-review-gate.yaml"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/api"
awk '/^        run: \|$/ {f=1; next} f && /^[^ ]/ {exit} f {print substr($0, 11)}' "$workflow" >"$work/gate.sh"
# The fake gh answers `gh api <path> --jq <program>` from the file $work/api/<path without its query, / as _>, with
# jq; no file is an API error. A file <that>.next takes its place after it was read once (a run that ends while the
# gate waits). The fake curl serves a job's log from $work/logs/<job id>; the fake sleep returns at once.
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
[ "$1" = api ] || { echo "fake gh: unexpected: $*" >&2; exit 2; }
path="${2%%\?*}"
program="."
[ "${3:-}" != --jq ] || program="$4"
file="$FAKE_DIR/api/$(tr '/' '_' <<<"$path")"
if [ -f "$file.once" ]; then rm "$file.once"; echo '{"message":"Bad Gateway"}'; echo "gh: HTTP 502" >&2; exit 1; fi
[ -f "$file" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
jq -r "$program" "$file"
[ ! -f "$file.next" ] || mv "$file.next" "$file"
FAKE
cat >"$work/bin/curl" <<'FAKE'
#!/usr/bin/env bash
url="${*: -1}"
[[ "$url" =~ ^https://api\.github\.com/repos/[^/]+/[^/]+/actions/jobs/([0-9]+)/logs$ ]] || { echo "fake curl: $url" >&2; exit 2; }
cat "$FAKE_DIR/logs/${BASH_REMATCH[1]}" 2>/dev/null || exit 22
FAKE
printf '#!/bin/sh\n' >"$work/bin/sleep"
chmod +x "$work/bin/gh" "$work/bin/curl" "$work/bin/sleep"
mkdir -p "$work/logs"

PASS=0
FAILS=0
bad() { echo "FAIL $*"; FAILS=$((FAILS + 1)); }
sha() { printf '%040x' "$1"; }
BASE="$(printf 'b%.0s' {1..40})"
REPO=o/r
LOGIN="$(sed -n 's/^          PIPELINE_LOGIN: //p' "$workflow")"
[ "$LOGIN" = Mivr ] || bad "the pipeline's identity is '$LOGIN', want Mivr"
api() { echo "$2" >"$work/api/$(tr '/' '_' <<<"repos/$REPO/$1")"; }
reset() { rm -f "$work/api/"* "$work/logs/"*; }
# merge <commit> <first parent> <second parent>: a merge of the queue
merge() { api "commits/$1" "{\"sha\":\"$1\",\"parents\":[{\"sha\":\"$2\"},{\"sha\":\"$3\"}]}"; }
# pr <number> <head> [state] [base]: the pull request of a head
pr() { api "commits/$2/pulls" "[{\"number\":$1,\"state\":\"${3:-open}\",\"base\":{\"ref\":\"${4:-main}\"},\"head\":{\"sha\":\"$2\"}}]"; }
# review <head> ["<state> [creator] [target url]"]...: the statuses of a head, newest first; the creator is the
# pipeline's identity unless given
review() {
  local head="$1" e state creator url link json="" sep=""
  shift
  for e in "$@"; do
    read -r state creator url <<<"$e"
    link=null
    [ -z "$url" ] || link="\"$url\""
    json="$json$sep{\"context\":\"Agent review\",\"state\":\"$state\",\"creator\":{\"login\":\"${creator:-$LOGIN}\"},\"target_url\":$link}"
    sep=","
  done
  api "commits/$head/statuses" "[{\"context\":\"other\",\"state\":\"success\",\"creator\":{\"login\":\"$LOGIN\"}}${json:+,$json}]"
}
# run <id> <workflow file> [key=value]...: a workflow run, by default of this repository on main, completed with
# success, named nothing, calling nothing. Keys: branch, repo, head_repo, status, conclusion, title, refs (the paths
# of the workflows it calls, comma-separated), next (the run to serve after this one is read: `in_progress` first).
run() {
  local id="$1" path="$2" kv branch=main repo="$REPO" head_repo="$REPO" status=completed conclusion=success title=""
  local refs="" next="" json
  shift 2
  for kv in "$@"; do
    case "$kv" in
      branch=*) branch="${kv#*=}" ;; repo=*) repo="${kv#*=}" ;; head_repo=*) head_repo="${kv#*=}" ;;
      status=*) status="${kv#*=}" ;; conclusion=*) conclusion="${kv#*=}" ;; title=*) title="${kv#*=}" ;;
      refs=*) refs="${kv#*=}" ;; next=*) next="${kv#*=}" ;;
    esac
  done
  json="$(jq -n --arg p ".github/workflows/$path" --arg b "$branch" --arg r "$repo" --arg h "$head_repo" --arg s "$status" \
    --arg c "$conclusion" --arg t "$title" --arg refs "$refs" \
    '{path: $p, head_branch: $b, repository: {full_name: $r}, head_repository: {full_name: $h}, status: $s,
      conclusion: (if $c == "" then null else $c end), display_title: $t,
      referenced_workflows: [$refs | split(",")[] | select(. != "") | {path: .}]}')"
  api "actions/runs/$id" "$json"
  [ -z "$next" ] || echo "$json" | jq --arg c "$next" '.status = "completed" | .conclusion = $c' \
    >"$work/api/$(tr '/' '_' <<<"repos/$REPO/actions/runs/$id").next"
}
# jobs <run id> ["<job id> <name> <conclusion>"]...: the jobs of a run; names may hold spaces, the conclusion is last
jobs() {
  local id="$1" e json="[]"
  shift
  for e in "$@"; do
    json="$(jq --arg id "${e%% *}" --arg rest "${e#* }" \
      '. + [{id: ($id | tonumber), name: ($rest | sub(" [^ ]+$"; "")), conclusion: ($rest | split(" ") | last)}]' <<<"$json")"
  done
  api "actions/runs/$id/jobs" "{\"jobs\": $json}"
}
# proof <job id> <head> [prefix]: the log of a floor proof that proved that head
proof() {
  # shellcheck disable=SC2016 # the backticks are the log's own
  printf '2026-12-15T10:02:07.1Z floor_pr: reading\n%s floor_pr: proven: %s is exactly `floor set 0.45.1`, also merged\n' \
    "${3:-2026-12-15T10:02:08.2398129Z}" "$2" >"$work/logs/$1"
}
FLOOR="$REPO/.github/workflows/dart-floor-pr.yaml@0123"
RUNS="https://github.com/$REPO/actions/runs"
# gate <want: pass|fail> <name> <head sha> <last pr> [base ref]: runs the script
gate() {
  local want="$1" name="$2" head="$3" last="$4" base_ref="${5:-refs/heads/main}" rc=0
  PATH="$work/bin:$PATH" FAKE_DIR="$work" GH_TOKEN=x REPO="$REPO" PIPELINE_LOGIN="$LOGIN" WAIT_SECONDS="${WAIT:-180}" \
    BASE_SHA="$BASE" HEAD_SHA="$head" BASE_REF="$base_ref" \
    HEAD_REF="refs/heads/gh-readonly-queue/main/pr-$last-$BASE" bash "$work/gate.sh" >"$work/out" 2>&1 || rc=$?
  if { [ "$want" = pass ] && [ "$rc" = 0 ]; } || { [ "$want" = fail ] && [ "$rc" != 0 ]; }; then
    PASS=$((PASS + 1))
  else
    bad "$name: want $want, exit $rc"
    sed 's/^/    /' "$work/out"
  fi
}
says() { grep -qF -- "$1" "$work/out" || bad "$2: no '$1' in: $(tr '\n' '|' <<<"$(cat "$work/out")")"; }

[ -s "$work/gate.sh" ] || { echo "FAIL no run script in $workflow"; exit 1; }
grep -q '^    name: Agent review$' "$workflow" || bad "the job is not named 'Agent review', the required check"
grep -q '^  merge_group:$' "$workflow" || bad "the workflow does not run on merge_group"
grep -q '^permissions: {}$' "$workflow" || bad "the workflow grants more than nothing at its top"
perms="$(awk '/^    permissions:$/ {f=1; next} f && /^    [a-z]/ {exit} f {print $1}' "$workflow" | tr '\n' ' ')"
[ "$perms" = "statuses: pull-requests: actions: " ] || bad "the job's permissions are '$perms', want statuses, pull-requests and actions (read)"
reads="$(awk '/^    permissions:$/ {f=1; next} f && /^    [a-z]/ {exit} f {print $2}' "$workflow" | sort -u | tr '\n' ' ')"
[ "$reads" = "read " ] || bad "the job's permissions are not all read: '$reads'"
if grep -q '[$]{{' "$work/gate.sh"; then bad "the script has an expression inline: event text goes through env"; fi

H1="$(sha 1)" H2="$(sha 2)" H3="$(sha 3)" M1="$(sha 11)" M2="$(sha 12)" M3="$(sha 13)"

reset; merge "$M1" "$BASE" "$H1"; pr 7 "$H1"; review "$H1" success
gate pass "one pull request, approved" "$M1" 7
says "#7 at $H1: Agent review success by Mivr" "one pull request, approved"

reset; merge "$M1" "$BASE" "$H1"; merge "$M2" "$M1" "$H2"; merge "$M3" "$M2" "$H3"
pr 7 "$H1"; pr 8 "$H2"; pr 9 "$H3"; review "$H1" success; review "$H2" success; review "$H3" success
gate pass "three pull requests, all approved" "$M3" 9

review "$H2"
gate fail "the middle one has no review" "$M3" 9
says "#8 at $H2: Agent review is missing, not success" "the middle one has no review"
review "$H2" failure
gate fail "the middle one has changes requested" "$M3" 9
review "$H2" pending
gate fail "the middle one is under review" "$M3" 9
review "$H2" error
gate fail "the middle one's review errored" "$M3" 9
review "$H2" failure success
gate fail "a newer failure over an older success" "$M3" 9
review "$H2" success failure
gate pass "a newer success over an older failure" "$M3" 9

pr 8 "$H2" closed
gate fail "a head with no open pull request" "$M3" 9
says "$H2: no open pull request to main has it as its head" "a head with no open pull request"
pr 8 "$H2" open release
gate fail "a pull request to another branch" "$M3" 9
pr 8 "$H2"
rm "$work/api/$(tr '/' '_' <<<"repos/$REPO/commits/$H2/pulls")"
gate fail "the pull requests of a head cannot be read" "$M3" 9
pr 8 "$H2"
gate fail "the last merge is not the pull request of the branch" "$M3" 8
says "the last merge of the group is not the head of #8" "the last merge is not the pull request of the branch"

# Whose status counts.
reset; merge "$M1" "$BASE" "$H1"; merge "$M2" "$M1" "$H2"; pr 7 "$H1"; pr 8 "$H2"; review "$H1" success
review "$H2" "success mayaganeva"
gate fail "a success by another writer" "$M2" 8
says "#8 at $H2: Agent review was set by mayaganeva, not by Mivr or a review workflow" "a success by another writer"
review "$H2" "success mayaganeva" success
gate fail "another writer's success over the pipeline's" "$M2" 8
review "$H2" "success Mivr-bot"
gate fail "a login that starts like the pipeline's" "$M2" 8
review "$H2" "success mivr"
gate fail "the pipeline's login in another case" "$M2" 8
bot() { review "$H2" "success github-actions[bot] $RUNS/$1"; }
# The review workflow: its run for this pull request and head, ended in success.
run 41 agent-review.yaml title="agent review PR#8 $H2"
bot 41
gate pass "the review run of this pull request and head" "$M2" 8
says "#8 at $H2: Agent review success by github-actions[bot]" "the review run of this pull request and head"
run 41 agent-review.yaml title="agent review PR#7 $H2"
gate fail "the review run of another pull request" "$M2" 8
says "the run 41 did not review #8 at $H2: agent review PR#7 $H2" "the review run of another pull request"
run 41 agent-review.yaml title="agent review PR#8 $H1"
gate fail "the review run of another head" "$M2" 8
run 41 agent-review.yaml title="agent review PR#8 $H2 again"
gate fail "a review run name with more after it" "$M2" 8
run 41 agent-review.yaml title="agent review PR#8 $H2" conclusion=failure
gate fail "the review run requested changes" "$M2" 8
says "the review run 41 ended failure" "the review run requested changes"
run 41 agent-review.yaml title="agent review PR#8 $H2" conclusion=cancelled
gate fail "the review run was cancelled" "$M2" 8
run 41 agent-review.yaml title="agent review PR#8 $H2" status=in_progress conclusion=
WAIT=0 gate fail "the review run has not ended, no time to wait" "$M2" 8
says "the run 41 has not ended after 0s" "the review run has not ended, no time to wait"
run 41 agent-review.yaml title="agent review PR#8 $H2" status=in_progress conclusion= next=success
gate pass "the review run ends while the gate waits" "$M2" 8
run 41 agent-review.yaml title="agent review PR#8 $H2" status=in_progress conclusion= next=failure
gate fail "the review run fails while the gate waits" "$M2" 8
run 41 agent-review.yaml title="agent review PR#8 $H2" branch=feature
gate fail "the review workflow on a branch" "$M2" 8
run 41 agent-review.yaml title="agent review PR#8 $H2" repo=x/r head_repo=x/r
gate fail "a review run of another repository" "$M2" 8
run 41 agent-review.yaml title="agent review PR#8 $H2" head_repo=x/r
gate fail "a review run of a fork's head" "$M2" 8
says "the run 41 is not of $REPO" "a review run of a fork's head"
run 41 dart-ci.yaml title="agent review PR#8 $H2"
gate fail "another workflow's run with the review's name" "$M2" 8
says "the run 41 (.github/workflows/dart-ci.yaml on main) is no review of $REPO" "another workflow's run with the review's name"
run 41 agent-review.yaml title="agent review PR#8 $H2"
review "$H2" "success simoViso $RUNS/41"
gate fail "another writer's success with the review run's link" "$M2" 8
review "$H2" "failure github-actions[bot] $RUNS/41"
gate fail "the review workflow's failure status" "$M2" 8
# The floor pull request's proof: the calling run, its job `prove` and the line of its log that names the head.
run 51 auto-release.yaml title="Auto release" refs="$REPO/.github/workflows/dart-tag.yaml@0123,$FLOOR"
jobs 51 "1 decide success" "2 floor / prove success" "3 floor / act success"
proof 2 "$H2"
bot 51
gate pass "the floor proof in an automatic release" "$M2" 8
run 51 auto-release.yaml title="Auto release" refs="$FLOOR" status=in_progress conclusion=
WAIT=0 gate pass "the floor proof while its run still goes on" "$M2" 8
run 51 auto-release.yaml title="Auto release" refs="$REPO/.github/workflows/dart-tag.yaml@0123"
gate fail "an automatic release that does not call the floor workflow" "$M2" 8
says "the run 51 does not call dart-floor-pr.yaml" "an automatic release that does not call the floor workflow"
run 51 auto-release.yaml title="Auto release" refs="x/r/.github/workflows/dart-floor-pr.yaml@0123"
gate fail "a run that calls another repository's floor workflow" "$M2" 8
run 51 auto-release.yaml refs="$FLOOR" branch=feature
gate fail "an automatic release on a branch" "$M2" 8
run 51 auto-release.yaml refs="$FLOOR"
proof 2 "$H1"
gate fail "the floor proof of another head" "$M2" 8
says "no passed job \`prove\` of the run 51 proved $H2" "the floor proof of another head"
proof 2 "$H2" "note:"
gate fail "the proof's words not at the start of a line" "$M2" 8
rm "$work/logs/2"
gate fail "the proof's log cannot be read" "$M2" 8
proof 2 "$H2"
jobs 51 "1 decide success" "2 floor / prove failure"
gate fail "the floor proof failed" "$M2" 8
jobs 51 "1 decide success" "2 floor / act success"
proof 2 "$H2"
gate fail "the proof's words in another job" "$M2" 8
jobs 51 "1 decide success" "2 floor / prove success"
rm "$work/api/$(tr '/' '_' <<<"repos/$REPO/actions/runs/51/jobs")"
gate fail "the jobs of the run cannot be read" "$M2" 8
run 51 auto-release.yaml refs="$FLOOR" status=in_progress conclusion=
jobs 51 "1 decide success"
WAIT=0 gate fail "a run whose proof has not come yet, no time to wait" "$M2" 8
run 52 dart-floor-pr.yaml title="Dart Floor PR"
jobs 52 "7 prove success"
proof 7 "$H2"
bot 52
gate pass "the floor workflow dispatched on main" "$M2" 8
run 53 dart-release.yaml branch=rules_dart-v0.46.0 refs="$FLOOR"
jobs 53 "8 floor / prove success"
proof 8 "$H2"
bot 53
gate pass "the floor proof in a release on its tag" "$M2" 8
run 53 dart-release.yaml refs="$FLOOR"
gate fail "the release workflow on main" "$M2" 8
run 53 dart-release.yaml branch=rules_flutter-v0.46.0 refs="$FLOOR"
gate fail "the release workflow on another module's tag" "$M2" 8
run 54 dart-tag.yaml refs="$FLOOR"
jobs 54 "9 release / floor / prove success"
proof 9 "$H2"
bot 54
gate pass "the floor proof in a tag run on main" "$M2" 8
run 56 flutter-tag.yaml refs="$REPO/.github/workflows/flutter-release.yaml@0123,$FLOOR"
jobs 56 "11 release / examples-pr / prove success"
proof 11 "$H2"
bot 56
gate pass "the floor proof in a Flutter tag run on main" "$M2" 8
run 56 flutter-tag.yaml refs="$REPO/.github/workflows/flutter-release.yaml@0123" branch=feature
gate fail "a Flutter tag run on a branch" "$M2" 8
run 57 flutter-release.yaml branch=rules_flutter-v0.46.0 refs="$FLOOR"
jobs 57 "12 examples-pr / prove success"
proof 12 "$H2"
bot 57
gate pass "the floor proof in a Flutter release on its tag" "$M2" 8
run 57 flutter-release.yaml refs="$FLOOR"
gate fail "the Flutter release workflow on main" "$M2" 8
run 57 flutter-release.yaml branch=rules_dart-v0.46.0 refs="$FLOOR"
gate fail "the Flutter release workflow on another module's tag" "$M2" 8
run 55 dart-ci.yaml refs="$FLOOR"
jobs 55 "10 floor / prove success"
proof 10 "$H2"
bot 55
gate fail "another workflow with a floor proof" "$M2" 8
bot 43
gate fail "a bot status whose run cannot be read" "$M2" 8
says "the run 43 cannot be read" "a bot status whose run cannot be read"
review "$H2" "success github-actions[bot]"
gate fail "a bot status with no link" "$M2" 8
says "its link is not a run of $REPO: none" "a bot status with no link"
review "$H2" "success github-actions[bot] https://github.com/x/r/actions/runs/41"
gate fail "a bot status linking another repository" "$M2" 8
review "$H2" "success github-actions[bot] $RUNS/41/attempts/1"
gate fail "a bot status linking more than a run" "$M2" 8

reset; api "commits/$M1" "{\"sha\":\"$M1\",\"parents\":[{\"sha\":\"$BASE\"}]}"; pr 7 "$H1"; review "$H1" success
gate fail "a squashed group (one parent)" "$M1" 7
says "is not a merge of the queue (1 parents)" "a squashed group (one parent)"
reset; merge "$M2" "$M1" "$H2"; pr 8 "$H2"; review "$H2" success
gate fail "a commit on the way down cannot be read" "$M2" 8
reset; merge "$M1" "$BASE" "$H1"; pr 7 "$H1"; review "$H1" success
gate fail "a group for another branch" "$M1" 7 refs/heads/release
PATH="$work/bin:$PATH" FAKE_DIR="$work" GH_TOKEN=x REPO="$REPO" BASE_SHA="$BASE" HEAD_SHA="$M1" BASE_REF=refs/heads/main \
  HEAD_REF='refs/heads/feature' bash "$work/gate.sh" >"$work/out" 2>&1 && bad "a branch that is not the queue's passes" || PASS=$((PASS + 1))
PATH="$work/bin:$PATH" FAKE_DIR="$work" GH_TOKEN=x REPO="$REPO" BASE_SHA="" HEAD_SHA="$M1" BASE_REF=refs/heads/main \
  HEAD_REF="refs/heads/gh-readonly-queue/main/pr-7-$BASE" bash "$work/gate.sh" >"$work/out" 2>&1 && bad "no base commit passes" || PASS=$((PASS + 1))
gate fail "the head is the base: no pull request" "$BASE" 7
# Every read may fail once: the error's body on stdout is not taken for the answer.
reset; merge "$M1" "$BASE" "$H1"; pr 7 "$H1"; review "$H1" "success github-actions[bot] $RUNS/41"
run 41 agent-review.yaml title="agent review PR#7 $H1"
for f in "$work/api/"*; do touch "$f.once"; done
gate pass "each read fails once" "$M1" 7
[ -z "$(find "$work/api" -name '*.once')" ] || bad "a read was not tried"
reset
prev="$BASE"
for k in $(seq 1 51); do m="$(sha $((100 + k)))"; h="$(sha $((300 + k)))"; merge "$m" "$prev" "$h"; pr "$k" "$h"; review "$h" success; prev="$m"; done
gate fail "more than 50 merges" "$prev" 51
says "no way down to the base within 50 merges" "more than 50 merges"

echo "agent_review_gate_test: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
