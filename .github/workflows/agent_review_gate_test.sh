#!/usr/bin/env bash
# Tests the script of agent-review-gate.yaml, taken from the workflow as it stands, against a fake gh: a merge group
# passes only when every pull request in it has `Agent review` at success on its own head. Offline, seconds.
set -o errexit -o nounset -o pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
workflow="$here/agent-review-gate.yaml"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/api"
awk '/^        run: \|$/ {f=1; next} f && /^[^ ]/ {exit} f {print substr($0, 11)}' "$workflow" >"$work/gate.sh"
# The fake gh answers `gh api <path> --jq <program>` from the file $work/api/<path, / as _>, with jq; no file is an
# API error.
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
[ "$1" = api ] || { echo "fake gh: unexpected: $*" >&2; exit 2; }
path="$2"
program="."
[ "${3:-}" != --jq ] || program="$4"
file="$FAKE_DIR/api/$(tr '/' '_' <<<"$path")"
[ -f "$file" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
jq -r "$program" "$file"
FAKE
chmod +x "$work/bin/gh"

PASS=0
FAILS=0
bad() { echo "FAIL $*"; FAILS=$((FAILS + 1)); }
sha() { printf '%040x' "$1"; }
BASE="$(printf 'b%.0s' {1..40})"
REPO=o/r
api() { echo "$2" >"$work/api/$(tr '/' '_' <<<"repos/$REPO/$1")"; }
reset() { rm -f "$work/api/"*; }
# merge <commit> <first parent> <second parent>: a merge of the queue
merge() { api "commits/$1" "{\"sha\":\"$1\",\"parents\":[{\"sha\":\"$2\"},{\"sha\":\"$3\"}]}"; }
# pr <number> <head> [state] [base]: the pull request of a head
pr() { api "commits/$2/pulls" "[{\"number\":$1,\"state\":\"${3:-open}\",\"base\":{\"ref\":\"${4:-main}\"},\"head\":{\"sha\":\"$2\"}}]"; }
# review <head> <state>...: the statuses of a head, newest first
review() {
  local head="$1" s json="" sep=""
  shift
  for s in "$@"; do json="$json$sep{\"context\":\"Agent review\",\"state\":\"$s\"}"; sep=","; done
  api "commits/$head/status" "{\"state\":\"success\",\"statuses\":[{\"context\":\"other\",\"state\":\"success\"}${json:+,$json}]}"
}
# gate <want: pass|fail> <name> <head sha> <last pr> [base ref]: runs the script
gate() {
  local want="$1" name="$2" head="$3" last="$4" base_ref="${5:-refs/heads/main}" rc=0
  PATH="$work/bin:$PATH" FAKE_DIR="$work" GH_TOKEN=x REPO="$REPO" BASE_SHA="$BASE" HEAD_SHA="$head" BASE_REF="$base_ref" \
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
[ "$perms" = "statuses: pull-requests: " ] || bad "the job's permissions are '$perms', want statuses and pull-requests (read)"
if grep -q '[$]{{' "$work/gate.sh"; then bad "the script has an expression inline: event text goes through env"; fi

H1="$(sha 1)" H2="$(sha 2)" H3="$(sha 3)" M1="$(sha 11)" M2="$(sha 12)" M3="$(sha 13)"

reset; merge "$M1" "$BASE" "$H1"; pr 7 "$H1"; review "$H1" success
gate pass "one pull request, approved" "$M1" 7
says "#7 at $H1: Agent review success" "one pull request, approved"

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
reset
prev="$BASE"
for k in $(seq 1 51); do m="$(sha $((100 + k)))"; h="$(sha $((300 + k)))"; merge "$m" "$prev" "$h"; pr "$k" "$h"; review "$h" success; prev="$m"; done
gate fail "more than 50 merges" "$prev" 51
says "no way down to the base within 50 merges" "more than 50 merges"

echo "agent_review_gate_test: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
