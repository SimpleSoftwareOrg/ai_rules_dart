#!/usr/bin/env bash
# Tests ci-main-red.yaml: runs its own step against a fake gh. Offline, seconds.
set -o errexit -o nounset -o pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
workflow="$here/ci-main-red.yaml"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"

cat >"$work/bin/gh" <<'FAKE'
#!/usr/bin/env bash
set -o errexit -o nounset -o pipefail
filter="" path=""
while [ $# -gt 0 ]; do
  case "$1" in
    issue) echo "$2 $3" >>"$FAKE_DIR/calls"; shift ;;
    --jq) filter="$2"; shift ;;
    --title) echo "title $2" >>"$FAKE_DIR/calls"; shift ;;
    --body-file) cat "$2" >"$FAKE_DIR/body"; shift ;;
    repos/*) path="$1" ;;
  esac
  shift
done
case "$path" in
  "") ;;
  */jobs\?*) jq -r "$filter" "$FAKE_DIR/jobs" ;;
  */check-runs/*/annotations*)
    path="${path#*/check-runs/}"
    [ -f "$FAKE_DIR/notes.${path%%/*}" ] || { echo '{"message": "Not Found"}'; exit 1; }
    jq -r "$filter" "$FAKE_DIR/notes.${path%%/*}" ;;
  */issues\?state=open*) jq -r "$filter" "$FAKE_DIR/issues" ;;
  *) echo "fake gh: unexpected $path" >&2; exit 2 ;;
esac
FAKE
chmod +x "$work/bin/gh"

fails=0
check() {
  local name="$1"
  shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; fails=$((fails + 1)); fi
}
lacks() { ! grep -Fq -- "$1" "$2"; }

# The step's script is the last block of the file.
sed -n '/^        run: |$/,$p' "$workflow" | sed '1d; s/^          //' >"$work/step.sh"
check "the step is found" grep -q "gh issue create" "$work/step.sh"

job() { printf '{"name": "%s", "conclusion": "%s", "id": %s, "html_url": "https://x/%s"}' "$1" "$2" "${3:-1}" "${3:-1}"; }
run() { # <jobs, comma separated> <open issues, comma separated>
  rm -f "$work/calls" "$work/body"
  touch "$work/calls" "$work/body"
  echo "{\"jobs\": [$1]}" >"$work/jobs"
  echo "[$2]" >"$work/issues"
  PATH="$work/bin:$PATH" FAKE_DIR="$work" RUNNER_TEMP="$work" GH_TOKEN=x REPO=o/r RUN=9 WORKFLOW="Flutter Full" \
    SHA=1111111111111 EVENT=push URL=https://x/runs/9 bash -e "$work/step.sh" >"$work/out" 2>&1 || echo "exit $?" >>"$work/calls"
}

leg="$(job "macOS core (toolchains)" failure 7)"
end="$(job Conclusion failure)"
ours='{"number": 42, "title": "Jobs failed on main (Flutter Full)"}'
other='{"number": 41, "title": "Jobs failed on main (Flutter CI)"}'
pull='{"number": 40, "title": "Jobs failed on main (Flutter Full)", "pull_request": {}}'

run "$leg, $end, $(job "test-macos (shard 1)" timed_out), $(job "coverage" success)" "$other, $pull"
check "a red run opens an issue" grep -Fxq "title Jobs failed on main (Flutter Full)" "$work/calls"
check "only one" test "$(grep -c create "$work/calls")" = 1
check "it names the failed job" grep -Fq "[macOS core (toolchains)](https://x/7)" "$work/body"
check "and the one that ran out of time" grep -Fq "test-macos (shard 1)" "$work/body"
check "not the conclusion" lacks "Conclusion" "$work/body"
check "not a green job" lacks "coverage" "$work/body"

echo '[{"message": null}, {"message": "Process completed with exit code 1."}]' >"$work/notes.7"
echo '[{"message": "The hosted runner lost communication with the server. Anything in your workflow that terminates the runner process, starves it for CPU/Memory, or blocks its network access can cause this error."}]' >"$work/notes.8"
echo '[{"message": "fetch failed on a network error ('"'Connect timed out'"'): running again, attempt 2 of 2"}]' >"$work/notes.9"
run "$leg, $(job lost failure 8), $(job net failure 9), $(job unread failure 6)" ""
check "a real fault has no hint" grep -Fxq -- "- [macOS core (toolchains)](https://x/7)" "$work/body"
check "a lost machine is named" grep -Fq -- "- [lost](https://x/8): the machine was lost. Often not the change, but a job that uses up the memory looks the same." "$work/body"
check "a network error too" grep -Fq -- "- [net](https://x/9): a download met a network error" "$work/body"
check "a job without readable annotations stays in the list" grep -Fxq -- "- [unread](https://x/6)" "$work/body"
run "$leg" "$other, $ours"
check "the next red run comments on that issue" grep -Fxq "comment 42" "$work/calls"
check "and opens none" lacks create "$work/calls"

run "$(job flake-sweep-nightly failure), $(job "flake-sweep-nightly (part 3)" failure), $(job "flake-sweep (part 1)" failure), $(job "Flake sweep (root)" failure), $end, $(job "Dart CI conclusion" failure)" ""
check "flake sweeps and conclusions alone report nothing" test ! -s "$work/calls"

# The trigger goes by the names that the files give themselves, and a wrong one is no error.
listed="$(sed -n 's/^    workflows: \[\(.*\)\]$/\1/p' "$workflow")"
for file in dart-ci flutter-ci dart-full flutter-full tool-tests-nightly dart-memory-gate; do
  name="$(sed -n 's/^name: //p' "$here/$file.yaml")"
  check "$file.yaml ($name) is watched" grep -Fq ", $name," <<<", $listed,"
done
# The run's name is a title (`Dart Full (cold)`): a nightly would get an issue of its own.
check "the issue has the workflow's name" grep -Fxq '          WORKFLOW: ${{ github.event.workflow.name }}' "$workflow"

[ "$fails" = 0 ]
