#!/usr/bin/env bash
# Runs the experiments of several lane branches, one after the other, each against its own checkout as $HEAD.
set -uo pipefail
BRANCHES="native-channels prebuilt-tools"
bad=0
for b in $BRANCHES; do
  echo "##### optlab/L5/$b" | tee -a "$GITHUB_STEP_SUMMARY"
  w="$GITHUB_WORKSPACE/x_$b"; git -C "$HEAD" worktree add --detach "$w" "origin/optlab/L5/$b" || { bad=1; continue; }
  echo "commit $(git -C "$w" rev-parse HEAD), base $(git -C "$BASE" rev-parse HEAD)" | tee -a "$GITHUB_STEP_SUMMARY"
  s=$SECONDS; mkdir -p "$RUNNER_TEMP/t_$b" "$GITHUB_WORKSPACE/optlab-out"
  (cd "$GITHUB_WORKSPACE" && HEAD="$w" AB="$w/.optlab/ab.py" RUNNER_TEMP="$RUNNER_TEMP/t_$b" bash "$w/.optlab/run.sh") || { bad=1; echo "##### $b FAILED" | tee -a "$GITHUB_STEP_SUMMARY"; }
  echo "##### $b took $((SECONDS - s)) s"
  mv "$GITHUB_WORKSPACE/optlab-out" "$RUNNER_TEMP/keep_$b"
  pkill -f 'A-server.jar|bazel-workers' || true; sleep 2
  chmod -R u+w ~/.cache/bazel/_bazel_*/????????????????????* "$RUNNER_TEMP/t_$b" 2>/dev/null; rm -rf ~/.cache/bazel/_bazel_*/????????????????????????????????  "$RUNNER_TEMP/t_$b"; df -h / | tail -1
done
mkdir -p "$GITHUB_WORKSPACE/optlab-out"; for b in $BRANCHES; do mv "$RUNNER_TEMP/keep_$b" "$GITHUB_WORKSPACE/optlab-out/$b" 2>/dev/null; done
exit $bad
