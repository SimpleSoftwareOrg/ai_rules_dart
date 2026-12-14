# Helpers of lane L2. One repository cache for all servers; the rules checkout is $BASE (arms: patches applied to it, built, reverted).
OUT="$GITHUB_WORKSPACE/optlab-out"; REPLAY="$HEAD/.optlab/replay.py"; TOOLS="$RUNNER_TEMP/tools"; mkdir -p "$TOOLS" "$OUT"
echo "common --repository_cache=$RUNNER_TEMP/repo-cache" >> ~/.bazelrc
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
# build_tool ARM [PATCH...]: the analyzer_summary snapshot of main with the patches, as $TOOLS/ARM.aot
build_tool() {
  local arm=$1; shift; cd "$BASE"
  for p in "$@"; do git apply "$HEAD/.optlab/patches/$p.patch"; done
  (cd rules_dart && bazel build --noshow_progress //dart/private/tools:analyzer_summary 2>&1 | tail -4 &&
    cp -L "$(bazel cquery --noshow_progress --output=files //dart/private/tools:analyzer_summary 2>/dev/null | grep -E '\.aot$' | head -1)" "$TOOLS/$arm.aot")
  git checkout -q -- . ; chmod u+w "$TOOLS/$arm.aot"; say "tool $arm: $(stat -c %s "$TOOLS/$arm.aot") bytes"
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
