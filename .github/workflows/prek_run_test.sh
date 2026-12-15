#!/usr/bin/env bash
# Tests .github/scripts/prek_run.sh with a fake `prek` on PATH: no hook can hold the pre-commit job, whether it waits
# for input, starts a pager, leaves a child behind or hangs. Offline, about 20 s.
set -o nounset -o pipefail
export LC_ALL=C

root="$(cd "$(dirname "$0")/../.." && pwd)"
script="$root/.github/scripts/prek_run.sh"
tmp="$(cd "$(mktemp -d)" && pwd -P)"
mark="stray-$$-$RANDOM"
trap 'pkill -f "$mark" 2>/dev/null; rm -rf "$tmp"' EXIT
passed=0 failed=0
check() { # <what> <command...>
  local what="$1"
  shift
  if "$@"; then passed=$((passed + 1)); else echo "FAIL: $what"; sed 's/^/    /' "$tmp/out"; failed=$((failed + 1)); fi
}
not() { ! "$@"; }

# The fake prek: `run` does what $HOOK says (a hook's behaviour), `cache dir` names $tmp/cache, `cache gc` is counted.
mkdir -p "$tmp/bin" "$tmp/cache"
cat >"$tmp/bin/prek" <<'FAKE'
#!/usr/bin/env bash
case "$1 ${2:-}" in
  "cache dir") echo "$PREK_CACHE"; exit 0 ;;
  "cache gc") echo gc >>"$PREK_CACHE/gc"; exit 0 ;;
esac
echo "run $*" >>"$PREK_CACHE/calls"
echo 'TRACE run{hook_id=the-hook}: Executing `cd /w && bash the_hook_test.sh`' >"$PREK_CACHE/prek.log"
case "$HOOK" in
  pass) echo "the hook..........Passed" ;;
  fail) echo "the hook..........Failed"; exit 3 ;;
  # Reads its input: with the step's stdin (a pipe that never closes) it waits forever.
  read) cat >/dev/null; echo "read to the end" ;;
  env) echo "GIT_PAGER=${GIT_PAGER:-} PAGER=${PAGER:-}" ;;
  # A background child that keeps the step's output open, in prek's group or a group of its own.
  child) (exec -a "$MARK" sleep 300) & echo "left a child" ;;
  own-group) perl -e 'setpgrp(0, 0); exec { "sleep" } $ARGV[0], 300' "$MARK" & echo "left a child in a group of its own" ;;
  hang) (exec -a "$MARK" sleep 300) & wait ;;
  # What hung the job: a `git grep` on a terminal starts a pager, and the pager waits for a key.
  pager) python3 - git -C "$REPO" grep -n needle <<'PTY' ;;
import os, sys
pid, fd = os.forkpty()
if pid == 0:
    os.execvp(sys.argv[1], sys.argv[1:])
while True:
    try:
        data = os.read(fd, 4096)
    except OSError:
        break
    if not data:
        break
    sys.stdout.write(data.decode(errors="replace"))
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
PTY
esac
FAKE
chmod +x "$tmp/bin/prek"
export PREK_CACHE="$tmp/cache" MARK="$mark"

run() { # <hook> [prek_run.sh arguments]: its status in $rc, its output in $tmp/out, its seconds in $took
  local start=$SECONDS
  rm -f "$tmp/cache/gc" "$tmp/cache/calls"
  rc=0
  # A guard of its own: a prek_run.sh that waits for a stray child would hang this test too.
  HOOK="$1" PATH="$tmp/bin:$PATH" perl -e 'alarm shift; exec @ARGV' 60 bash "$script" "${@:2}" \
    </dev/zero >"$tmp/out" 2>&1 || rc=$?
  took=$((SECONDS - start))
}
alive() { pgrep -f "$mark" >/dev/null; }

run pass
check "a pass passes" [ "$rc" = 0 ]
check "the options are prek-action's, --all-files by default" grep -qx 'run run --show-diff-on-failure --color=always --all-files' "$tmp/cache/calls"
check "the cache is pruned after a pass" [ -f "$tmp/cache/gc" ]
check "prek's log is shown" grep -q '::group::Prek verbose logs' "$tmp/out"
run pass --files a b
check "other options go to prek" grep -qx 'run run --show-diff-on-failure --color=always --files a b' "$tmp/cache/calls"

run fail
check "a failure keeps prek's status" [ "$rc" = 3 ]
check "no pruning after a failure" not [ -f "$tmp/cache/gc" ]

run read
check "a hook that reads its input gets none" eval '[ "$rc" = 0 ] && grep -q "read to the end" "$tmp/out"'
run env
check "no pager for any hook" grep -qx 'GIT_PAGER=cat PAGER=cat' "$tmp/out"

run child
check "a child left behind does not hold the step" eval '[ "$rc" = 0 ] && [ "$took" -lt 15 ]'
check "it is named" grep -q '::warning title=pre-commit::a hook left processes running' "$tmp/out"
check "and killed" not alive
if [ -d /proc/self ]; then
  run own-group
  check "a child in a group of its own is found by the token (Linux)" eval '[ "$rc" = 0 ] && [ "$took" -lt 15 ] && grep -q "$mark" "$tmp/out"'
  check "and killed (Linux)" not alive
fi

PREK_LIMIT=3 run hang
check "a stuck hook fails at the limit" eval '[ "$rc" = 124 ] && [ "$took" -lt 15 ]'
check "it says so" grep -q '::error title=pre-commit::prek ran for over 3 s' "$tmp/out"
check "it names the hook prek started last" grep -qx '  cd /w && bash the_hook_test.sh' "$tmp/out"
check "it shows what still ran" grep -q "$mark" "$tmp/out"
check "nothing is left" not alive

if command -v python3 >/dev/null && python3 -c 'import os; os.waitstatus_to_exitcode' 2>/dev/null; then
  export REPO="$tmp/repo"
  git init -q "$REPO" && echo needle >"$REPO/f" && git -C "$REPO" add f
  # The pager git would start: one that waits, like `less` on a terminal with no keys.
  GIT_PAGER="sleep 300" PAGER="sleep 300" PREK_LIMIT=20 run pager
  check "a hook's git grep on a terminal starts no pager" eval '[ "$rc" = 0 ] && [ "$took" -lt 15 ] && grep -q "f:1:needle" "$tmp/out"'
fi

rc=0 msg="$(PREK_LIMIT=soon bash "$script" 2>&1)" || rc=$?
check "a bad PREK_LIMIT is named" eval '[ "$rc" = 2 ] && grep -q "PREK_LIMIT must be a positive integer" <<<"$msg"'

# dart-ci.yaml's pre-commit job runs the hooks through it, with prek-action only installing prek.
job="$(awk '$0 == "  pre-commit:" {f=1; next} f && /^  [A-Za-z0-9_-]+:$/ {exit} f' "$root/.github/workflows/dart-ci.yaml")"
check "the pre-commit job runs the hooks through prek_run.sh" grep -qx '        run: .github/scripts/prek_run.sh --all-files' <<<"$job"
check "prek-action only installs prek there" eval 'grep -qx "          install-only: true" <<<"$job"'

echo "prek_run_test: $passed passed, $failed failed"
[ "$failed" = 0 ]
