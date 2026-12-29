#!/usr/bin/env bash
# Tests release_list_issues.sh against a fake `gh`, and that both tag workflows run it before they start
# anything. Offline, a second.
set -o errexit -o nounset -o pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
PASS=0
FAILS=0
mkdir "$work/bin"
# Fake gh: prints $work/issues, or fails without that file. Another call than the one expected fails too.
cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
[ "$*" = "api --paginate repos/o/r/issues?state=open&creator=github-actions%5Bbot%5D&per_page=100" ] ||
  { echo "fake gh: $*" >&2; exit 2; }
cat "$FAKE_ISSUES" 2>/dev/null || { echo '{"message":"Bad gateway"}'; echo "HTTP 502" >&2; exit 1; }
FAKE
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH" FAKE_ISSUES="$work/issues" REPO=o/r GH_TOKEN=x GITHUB_STEP_SUMMARY="$work/summary"

verdict() { # verdict <name> <ok: 0 or 1> [<log of the failure>]
  if [ "$2" -eq 0 ]; then PASS=$((PASS + 1)); else
    FAILS=$((FAILS + 1))
    echo "FAIL $1: ${3:-}"
  fi
}
# check <name> <warnings> <the whole summary>: the exit code is 0 in every case
check() {
  local name="$1" warnings="$2" want="$3" rc=0 log bad=0
  : >"$work/summary"
  log="$(bash "$here/release_list_issues.sh" 2>&1)" || rc=$?
  [ "$rc" -eq 0 ] && [ "$(grep -c '^::warning::' <<<"$log")" -eq "$warnings" ] && [ "$(cat "$work/summary")" = "$want" ] || bad=1
  verdict "$name" "$bad" "exit $rc: $log / summary: $(cat "$work/summary")"
}
issue() { # issue <number> <title> <date> [<label>] [<more fields>]
  printf '{"number":%s,"title":"%s","updated_at":"%sT01:02:03Z","html_url":"https://x/%s","labels":[%s]%s}' \
    "$1" "$2" "$3" "$1" "${4:+{\"name\":\"$4\"\}}" "${5:-}"
}
head="Issues of our own automation that are open. They stop nothing; is one of them about this release?"

echo '[]' >"$work/issues"
check "none open" 0 "Issues of our own automation: none is open"
echo "[$(issue 1 'Flake sweep: //a:t' 2026-01-02 flake-sweep),$(issue 2 'Add Dart 9' 2026-01-03)]" >"$work/issues"
check "two open, the newest first" 0 "$head

- https://x/2 Add Dart 9 (last change 2026-01-03)
- https://x/1 Flake sweep: //a:t (last change 2026-01-02)"
echo "[$(issue 1 one 2026-01-02)]
[$(issue 2 two 2026-01-01)]" >"$work/issues"
check "two pages" 0 "$head

- https://x/1 one (last change 2026-01-02)
- https://x/2 two (last change 2026-01-01)"
echo "[$(issue 1 'Real app gate: a does not build' 2026-01-02 real-app-gate),$(issue 2 'a pull request' 2026-01-02 '' ',"pull_request":{}')]" >"$work/issues"
check "neither the real-app gate's nor pull requests" 0 "Issues of our own automation: none is open"
rm "$work/issues"
check "GitHub does not answer" 1 ""
for answer in "" "null" "{}" "<html>"; do
  echo "$answer" >"$work/issues"
  check "GitHub answers with: $answer" 1 ""
done

for module in dart flutter; do
  # The step comes before the one that makes the temporary tag and starts the cold runs.
  awk '/release_list_issues\.sh/ { seen = 1 } /name="cold\// { exit !seen } END { exit !seen }' "$here/$module-tag.yaml" && rc=0 || rc=1
  verdict "$module-tag.yaml runs it first" "$rc"
done

echo "release_list_issues_test: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
