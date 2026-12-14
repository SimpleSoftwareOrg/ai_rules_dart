#!/usr/bin/env bash
# Several experiments in one job: each variant branch with its own pair of checkouts and temp directory. A failing one does not stop the others.
set -uo pipefail
RT="$RUNNER_TEMP"; OUT="$GITHUB_WORKSPACE/optlab-out"; REPO="$HEAD"; MAIN=$(git -C "$BASE" rev-parse HEAD); bad=""
mkdir -p "$RT/dc" "$RT/rc"
for v in pod-source dead-code json-check zsign-resources; do
  export BASE="$GITHUB_WORKSPACE/a-$v" HEAD="$GITHUB_WORKSPACE/b-$v" RUNNER_TEMP="$RT/$v"; export AB="$HEAD/.optlab/ab.py"
  git -C "$REPO" worktree add -q --detach "$BASE" "$MAIN" && git -C "$REPO" worktree add -q --detach "$HEAD" "origin/optlab/L6/$v" || { bad="$bad $v"; continue; }
  mkdir -p "$RUNNER_TEMP"; ln -s "$RT/dc" "$RUNNER_TEMP/dc"; ln -s "$RT/rc" "$RUNNER_TEMP/rc"
  echo "## $v at $(git -C "$HEAD" rev-parse --short=9 HEAD) against main $(git -C "$BASE" rev-parse --short=9 HEAD)" | tee -a "$GITHUB_STEP_SUMMARY"
  t0=$SECONDS; (cd "$GITHUB_WORKSPACE" && timeout 1500 bash "$HEAD/.optlab/run.sh") > "$OUT/$v.full.log" 2>&1; rc=$?
  if [[ $rc == 0 ]]; then grep -vE 'Loading:|Analyzing:|currently loading|^\[[0-9,]+ / |up-to-date|^Aspect|^ *$' "$OUT/$v.full.log" | tail -110 | cut -c1-600
  else bad="$bad $v"; tail -120 "$OUT/$v.full.log" | cut -c1-600; fi
  echo "$v: exit code $rc after $((SECONDS - t0)) s" | tee -a "$GITHUB_STEP_SUMMARY"
  pkill -f A-server.jar; sleep 2; chmod -R u+w "$RUNNER_TEMP" 2>/dev/null; rm -rf "$RUNNER_TEMP"; df -h "$RT" | tail -1
done
[[ -z "$bad" ]] || { echo "failed:$bad"; exit 1; }
