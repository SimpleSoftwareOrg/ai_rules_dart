#!/usr/bin/env bash
# Runs the hooks for dart-ci.yaml's pre-commit job (`prek run`) so that no hook can hold the job.
# .github/workflows/prek_run_test.sh tests it.
#
#   prek_run.sh [prek run options]      (default: --all-files)
#
# Why: from 2026-12-15 16:58 UTC every pre-commit job hung after its last output until the 15-minute timeout. prek runs
# a hook on a terminal of its own (for colour), so the `git grep` of a hook test started a pager, and the pager waited
# for a key that never came (run 49623149428 shows the process tree). So:
# - GIT_PAGER and PAGER are `cat`, and stdin is /dev/null: nothing a hook starts can wait for input.
# - prek runs in a process group of its own. What a hook leaves running there after prek ended (a background child
#   that holds the step's output) is named in a warning and killed. On Linux, a process that left the group (setsid) is
#   found by a token in its environment.
# - After PREK_LIMIT seconds (default 600; a whole run takes about 6 minutes) the processes still running are printed,
#   with the last hooks prek started, all of them are killed, and the step fails with 124: a stuck hook costs 10
#   minutes and names itself, instead of a timeout with no word on the cause.
# Then, as j178/prek-action did when it ran prek: `prek cache gc` after a pass, and prek's verbose log in a group.
set -o nounset -o pipefail

limit="${PREK_LIMIT:-600}"
[[ "$limit" =~ ^[1-9][0-9]*$ ]] || { echo "prek_run.sh: PREK_LIMIT must be a positive integer, got '$limit'" >&2; exit 2; }
[ "$#" -gt 0 ] || set -- --all-files
export GIT_PAGER=cat PAGER=cat
token="prek-run-$$-$RANDOM$RANDOM"

members() { # the processes prek and its hooks started that still run: its process group, and on Linux the token
  {
    ps -eo pid=,pgid= | awk -v g="$pid" '$2 == g { print $1 }'
    if [ -d /proc/self ]; then
      grep -lsaF "PREK_RUN_TOKEN=$token" /proc/[0-9]*/environ 2>/dev/null | cut -d/ -f3
    fi
  } | sort -un | grep -vx "$$" || true
}
show() { # <pids>
  # shellcheck disable=SC2086 # a list of pids
  [ -n "$1" ] && ps -o pid=,ppid=,pgid=,stat=,etime=,args= -p "$(tr '\n' ',' <<<"$1" | sed 's/,$//')" 2>/dev/null | cut -c1-240
}
stop() { # <pids>
  local p
  for p in $1; do kill -TERM "$p" 2>/dev/null; done
  sleep 1
  for p in $1; do kill -KILL "$p" 2>/dev/null; done
}

# The token only in prek's environment, not in this script's: its own children are not prek's.
PREK_RUN_TOKEN="$token" perl -e 'setpgrp(0, 0); exec @ARGV or die "prek_run.sh: cannot run $ARGV[0]: $!\n"' \
  prek run --show-diff-on-failure --color=always "$@" </dev/null &
pid=$!
trap 'stop "$(members)"; exit 143' INT TERM

deadline=$((SECONDS + limit))
while kill -0 "$pid" 2>/dev/null && [ "$SECONDS" -lt "$deadline" ]; do
  sleep 1 &
  wait $! 2>/dev/null
done

log="$(prek cache dir --no-log-file --color=never 2>/dev/null)/prek.log" || log=""
if kill -0 "$pid" 2>/dev/null; then
  left="$(members)"
  echo "::error title=pre-commit::prek ran for over $limit s: a hook is stuck. Still running:"
  show "$left"
  if [ -f "$log" ]; then
    echo "The last hooks prek started:"
    grep -E 'Executing `' "$log" | tail -n 3 | sed 's/.*Executing `/  /; s/`$//' | cut -c1-240
  fi
  stop "$left"
  wait "$pid" 2>/dev/null
  rc=124
else
  rc=0
  wait "$pid" || rc=$?
  left="$(members)"
  if [ -n "$left" ]; then
    echo "::warning title=pre-commit::a hook left processes running after prek ended; they are killed:"
    show "$left"
    stop "$left"
  fi
fi

if [ "$rc" = 0 ]; then
  echo "::group::Pruning prek cache"
  prek cache gc -v </dev/null || echo "prek cache gc failed (not an error of the hooks)"
  echo "::endgroup::"
fi
if [ -f "$log" ]; then
  echo "::group::Prek verbose logs"
  cat "$log"
  echo "::endgroup::"
fi
exit "$rc"
