#!/usr/bin/env bash
# Runs each experiment of .optlab/list ("NAME COMMIT" or "NAME head") on its own tree of the rules. One that fails is reported and the next one runs.
set -uo pipefail
export LAB="$HEAD/.optlab"; export REAL="$HEAD"; . "$LAB/lib.sh"; mkdir -p "$RUNNER_TEMP/v"
bad=0
while read -r n c; do
  [ -z "$n" ] && continue
  v="$REAL"; if [ "$c" != head ]; then v="$RUNNER_TEMP/v/$n"; git -C "$REAL" worktree add -q --detach "$v" "$c" || { say "- VARIANT $n: no checkout of $c"; continue; }; fi
  s=$(date +%s); echo "######## $n at $(git -C "$v" rev-parse --short HEAD)"
  HEAD="$v" bash -euo pipefail "$LAB/x/$n.sh" < /dev/null 2>&1 | tee "$OUT/$n.full.log"; r=${PIPESTATUS[0]}
  if [ "$r" -ne 0 ]; then say "- VARIANT $n FAILED, exit $r"; case "$n" in tests|e4t) bad=1;; esac; echo "---- last 100 lines of $n"; tail -n 100 "$OUT/$n.full.log"; for f in "$OUT/$n".*.log; do [ "$f" = "$OUT/$n.full.log" ] || { echo "---- $f"; tail -n 100 "$f"; }; done
  else say "- VARIANT $n done in $(( $(date +%s) - s )) s"; fi
  for d in "$WS"/*/; do [ -e "$d/MODULE.bazel" ] && (cd "$d" && "$BZ" shutdown > /dev/null 2>&1); done
  chmod -R u+w "$RUNNER_TEMP/ob" 2>/dev/null; rm -rf "$RUNNER_TEMP/ob" "$WS"; mkdir -p "$WS"; df -h / | tail -1
done < "$LAB/list"
exit $bad
