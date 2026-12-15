# sections.sh: source it from run.sh. Every part of an experiment is a function that runs on its own.
#
#   . "$HEAD/.optlab/sections.sh"
#   smoke   check_helpers            # first: every helper and variant once on the smallest input, untimed. Fails or takes
#                                    # more than SMOKE_LIMIT (170) seconds -> the job stops here and frees the slot.
#   section build  make_workspaces   # NAME FUNCTION [NEEDED SECTION...]: skipped (and red) when a needed one did not pass
#   section timing compare build
#   finish                           # the list of sections; exit 1 if any did not pass
#
# A function runs in a subshell with `set -euo pipefail` in $GITHUB_WORKSPACE, so its variables and `cd` end with it:
# pass results on in files. Its output is printed when it ends: all of it, or the last 100 lines if it failed (the whole
# text is in optlab-out/sections/NAME.log). SECTION_LIMIT (seconds, default 1200) ends one that hangs.
# In a function, `last 3 bazel build ...` prints the last 3 lines of a command, or its last 100 when it fails.
# Give `last` a command, not a function: `set -e` does not act inside a function it runs.
# Runs with bash 3.2 (macOS) and later.
SECTIONS_OUT="${GITHUB_WORKSPACE:?}/optlab-out/sections"; mkdir -p "$SECTIONS_OUT"
SECTIONS_TABLE=""; SECTIONS_PASSED=" "; SECTIONS_BAD=0; SECTIONS_RC=0

last() {
  local n="$1" rc=0 f; shift
  f="$(mktemp "${TMPDIR:-/tmp}/last.XXXXXX")"
  "$@" > "$f" 2>&1 || rc=$?
  if [ "$rc" = 0 ]; then tail -n "$n" "$f"; else tail -n 100 "$f"; echo "FAILED with $rc: $*"; fi
  rm -f "$f"; return "$rc"
}

_sections_note() { # NAME RESULT SECONDS
  SECTIONS_TABLE="$SECTIONS_TABLE| $1 | $2 | $3 |
"
}

# NAME FUNCTION LIMIT: leaves the function's exit code in SECTIONS_RC, 124 after LIMIT seconds. Never call it in an `if`,
# `&&` or `||`: bash then ignores `set -e` in everything below it, and a failing section would pass.
_sections_run() {
  local name="$1" fn="$2" limit="$3" log="$SECTIONS_OUT/$1.log" start=$SECONDS pid rc late=0
  rm -f "$log.done"
  set +e; set -m # a process group of its own, so that a section that hangs ends with its children
  (
    set +m; set -Eeuo pipefail; cd "$GITHUB_WORKSPACE"
    failed=""; trap 'failed="\"$BASH_COMMAND\" failed at line $LINENO"' ERR
    trap 'rc=$?; [ "$rc" = 0 ] || echo "section ended with $rc: ${failed:-no command recorded}"' EXIT
    "$fn"
    : > "$log.done" # only a function that reached its end writes this
  ) > "$log" 2>&1 < /dev/null &
  pid=$!; set +m
  while kill -0 "$pid" 2> /dev/null; do
    if [ $((SECONDS - start)) -ge "$limit" ]; then
      late=1; kill -TERM -- "-$pid" 2> /dev/null; sleep 2; kill -KILL -- "-$pid" 2> /dev/null; break
    fi
    sleep 1
  done
  wait "$pid" 2> /dev/null; rc=$?
  [ "$late" = 0 ] || { rc=124; echo "section $name: ended after its limit of $limit s" >> "$log"; }
  [ -e "$log.done" ] || [ "$rc" != 0 ] || { rc=1; echo "section $name: left before its end with exit code 0" >> "$log"; }
  rm -f "$log.done"
  echo "== section $name: $([ "$rc" = 0 ] && echo passed || echo "FAILED with $rc, last 100 lines") ($((SECONDS - start)) s)"
  if [ "$rc" = 0 ]; then cat "$log"; _sections_note "$name" passed "$((SECONDS - start))"; else tail -n 100 "$log"; _sections_note "$name" "**failed ($rc)**" "$((SECONDS - start))"; SECTIONS_BAD=1; fi
  SECTIONS_RC=$rc; set -e
}

section() { # NAME FUNCTION [NEEDED SECTION...]
  local name="$1" fn="$2" n; shift 2
  for n in "$@"; do
    case "$SECTIONS_PASSED" in
      *" $n "*) ;;
      *) echo "== section $name: not run, it needs $n"; _sections_note "$name" "**not run, needs $n**" 0; SECTIONS_BAD=1; return 0 ;;
    esac
  done
  _sections_run "$name" "$fn" "${SECTION_LIMIT:-1200}"
  if [ "$SECTIONS_RC" = 0 ]; then SECTIONS_PASSED="$SECTIONS_PASSED$name "; fi
  return 0
}

smoke() { # FUNCTION
  _sections_run smoke "$1" "${SMOKE_LIMIT:-170}"
  if [ "$SECTIONS_RC" = 0 ]; then SECTIONS_PASSED="${SECTIONS_PASSED}smoke "; else echo "smoke failed: nothing was measured"; finish; fi
}

finish() {
  printf '\n== sections\n| section | result | seconds |\n|---|---|---|\n%s' "$SECTIONS_TABLE" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
  exit "$SECTIONS_BAD"
}

# pick ARGS...: grep for reports. A grep that finds nothing (exit 1), or that `head` cuts off (SIGPIPE, 141), fails a
# section under `set -eo pipefail`; `pick PATTERN FILE | head` does not.
pick() { grep "$@" || true; }
