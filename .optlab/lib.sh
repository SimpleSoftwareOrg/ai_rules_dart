# Helpers of lane L2. One repository cache for all servers; the rules checkout is $BASE (arms: patches applied to it, built, reverted).
OUT="$GITHUB_WORKSPACE/optlab-out"; REPLAY="$HEAD/.optlab/replay.py"; TOOLS="$RUNNER_TEMP/tools"; mkdir -p "$TOOLS" "$OUT"
python3 -c 'import os, sys; f = os.path.expanduser("~/.bazelrc"); open(f, "w").write("".join(l for l in open(f) if "output_base" not in l))' 2> /dev/null ||
  python -c 'import os, sys; f = os.path.expanduser("~/.bazelrc"); open(f, "w").write("".join(l for l in open(f) if "output_base" not in l))'  # one output base per workspace: setup-bazel names one for all
echo "common --repository_cache=$RUNNER_TEMP/repo-cache" >> ~/.bazelrc
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
# build_tool ARM [PATCH...]: the analyzer_summary snapshot of main with the patches, as $TOOLS/ARM.aot
build_tool() {
  local arm=$1 ok=1; shift; cd "$BASE"
  for p in "$@"; do git apply "$HEAD/.optlab/patches/$p.patch"; done
  (cd rules_dart && bazel build --noshow_progress //dart/private/tools:analyzer_summary > "$OUT/build-$arm.txt" 2>&1 &&
    cp -L bazel-bin/dart/private/tools/analyzer_summary.aot "$TOOLS/$arm.aot") || ok=0
  git checkout -q -- .
  if [ $ok = 0 ]; then say "tool $arm does not build:"; grep -vE '^(INFO|Loading|Analyzing)' "$OUT/build-$arm.txt" | cut -c1-600 | head -40; return 0; fi
  chmod u+w "$TOOLS/$arm.aot"; say "tool $arm: $(wc -c < "$TOOLS/$arm.aot" | tr -d " ") bytes"
}
# phases PROFILE: seconds of the action time by mnemonic
profile_table() {
  python3 - "$1" <<'PY' | tee -a "$GITHUB_STEP_SUMMARY"
import gzip, json, sys
from collections import defaultdict
ev = json.load(gzip.open(sys.argv[1]))["traceEvents"]; m = defaultdict(lambda: [0, 0.0]); ph = []
for e in ev:
    if e.get("cat") == "action processing":
        k = e.get("args", {}).get("mnemonic", e.get("name", "?").split()[0]); m[k][0] += 1; m[k][1] += e.get("dur", 0) / 1e6
    if e.get("cat") == "build phase marker": ph.append((e["name"], e["ts"] / 1e6))
print("phases:", ", ".join(f"{n} @{t:.1f}s" for n, t in ph)); print("\n| mnemonic | actions | seconds |\n|---|---|---|")
for k, (n, s) in sorted(m.items(), key=lambda x: -x[1][1])[:20]: print(f"| {k} | {n} | {s:.1f} |")
PY
}
# arm NAME [PATCH...]: a checkout of main with the patches, at $GITHUB_WORKSPACE/arm-NAME
arm() {
  local n=$1; shift; git -C "$BASE" worktree add -q --detach "$GITHUB_WORKSPACE/arm-$n" HEAD
  for p in "$@"; do git -C "$GITHUB_WORKSPACE/arm-$n" apply "$HEAD/.optlab/patches/$p.patch"; done
}
# gen NAME ARGS...: one generated workspace per arm in $ARMS, at $RUNNER_TEMP/ws/ARM-NAME
gen() {
  local n=$1 a; shift; cp "$BASE/rules_dart/.bazelversion" "$BASE/rules_dart/tools/.bazelversion"
  for a in $ARMS; do (cd "$BASE/rules_dart/tools" && bazel run --noshow_progress //perf:bench -- generate "$@" --out="$RUNNER_TEMP/ws/$a-$n" --repo="$GITHUB_WORKSPACE/arm-$a" 2>&1 | tail -1); done
  (cd "$BASE/rules_dart/tools" && bazel shutdown)
}
