#!/usr/bin/env bash
# Tests release_check_apps.sh against a fake `gh`, and that both tag workflows run it before they start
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
[ "$*" = "issue list --repo o/r --label real-app-gate --state open --limit 100 --json number,title,url" ] ||
  { echo "fake gh: $*" >&2; exit 2; }
cat "$FAKE_ISSUES" 2>/dev/null || { echo "HTTP 502" >&2; exit 1; }
FAKE
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH" FAKE_ISSUES="$work/issues" REPO=o/r GH_TOKEN=x GITHUB_STEP_SUMMARY="$work/summary"

verdict() { # verdict <name> <ok: 0 or 1> [<log of the failure>]
  if [ "$2" -eq 0 ]; then PASS=$((PASS + 1)); else
    FAILS=$((FAILS + 1))
    echo "FAIL $1: ${3:-}"
  fi
}
# check <name> <exit code> <accepted> <text in the summary, or "-" for an empty one>...
check() {
  local name="$1" want="$2" accepted="$3" rc=0 log text bad=0
  shift 3
  : >"$work/summary"
  log="$(bash "$here/release_check_apps.sh" "$accepted" 2>&1)" || rc=$?
  [ "$rc" -eq "$want" ] || bad=1
  for text in "$@"; do
    if [ "$text" = - ]; then [ ! -s "$work/summary" ] || bad=1; else grep -Fq -- "$text" "$work/summary" || bad=1; fi
  done
  verdict "$name" "$bad" "exit $rc, not $want: $log / summary: $(cat "$work/summary")"
}
issue() { printf '{"number":%s,"title":"Real app gate: %s does not build","url":"https://github.com/o/r/issues/%s"}' "$1" "$2" "$1"; }

echo '[]' >"$work/issues"
check "none open" 0 "" "no other issue"
check "none open, one accepted" 0 "12" "no open issue with the label real-app-gate: 12"
echo "[$(issue 12 demo)]" >"$work/issues"
check "one open" 1 "" "Stopped by the open issue https://github.com/o/r/issues/12 (Real app gate: demo does not build)"
check "one accepted" 0 "12" "Released with the open issue https://github.com/o/r/issues/12"
check "accepted as #12" 0 "#12" "Released with the open issue https://github.com/o/r/issues/12"
for wrong in 13 1 2 112 121 "1 2"; do
  check "a wrong number accepted: $wrong" 1 "$wrong" "Stopped by the open issue https://github.com/o/r/issues/12" "no open issue with the label real-app-gate: $wrong"
done
echo "[$(issue 12 demo),$(issue 34 other)]" >"$work/issues"
check "one of two accepted" 1 "12" "Released with the open issue https://github.com/o/r/issues/12" "Stopped by the open issue https://github.com/o/r/issues/34"
check "both accepted" 0 "12, 34" "issues/12" "issues/34"
check "both accepted, with a comma only" 0 "34,12" "issues/12" "issues/34"
for bad in all '12;34' '*' $'12\n34' '$(id)'; do
  check "no list of numbers: $(printf %q "$bad")" 2 "$bad" -
done
rm "$work/issues"
check "GitHub does not answer" 1 "" -
check "GitHub does not answer, one accepted" 1 "12" -
for answer in "" "null" "{}" "<html>"; do
  echo "$answer" >"$work/issues"
  check "GitHub answers with: $answer" 1 "12" -
done

grep -Fqx "const String issueLabel = 'real-app-gate';" "$here/../../rules_flutter/tools/real_apps/lib/report.dart" && rc=0 || rc=1
verdict "the label of the gate" "$rc" "not found in report.dart"
for module in dart flutter; do
  # The step comes before the one that makes the temporary tag and starts the cold runs.
  awk '/release_check_apps\.sh "\$ACCEPTED"/ { seen = 1 } /name="cold\// { exit !seen } END { exit !seen }' "$here/$module-tag.yaml" && rc=0 || rc=1
  verdict "$module-tag.yaml runs it first" "$rc"
done

echo "release_check_apps_test: $PASS passed, $FAILS failed"
[ "$FAILS" -eq 0 ]
