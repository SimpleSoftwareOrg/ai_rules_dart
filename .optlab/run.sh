#!/usr/bin/env bash
# L2: the analyzer tool's worker on a deep graph. h3: does not prune a tree it has just laid out; h5: keeps which libraries a
# dependency summary holds by its digest; h1235: both, with h1 (no second parse for `part of`) and h2 (no symlink walk per summary).
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
export ARMS=base
arm base
for a in base h3 h5 h1235; do if [ $a = base ]; then build_tool base; else build_tool $a $a; fi; done
(cd "$BASE/rules_dart" && bazel shutdown)
gen deep --libraries=600 --shape=deep
cd "$RUNNER_TEMP/ws/base-deep"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
bazel --host_jvm_args=-Xmx2500m build --noshow_progress --profile="$OUT/deep.gz" "${X[@]}" //... 2>&1 | tail -4; profile_table "$OUT/deep.gz"
bazel aquery --noshow_progress "${X[@]}" --include_param_files --output=jsonproto "mnemonic('DartAnalyze.*', deps(//...))" > "$RUNNER_TEMP/aq.json" 2> "$RUNNER_TEMP/aq.err" || { tail -5 "$RUNNER_TEMP/aq.err"; exit 1; }
E=$(bazel info execution_root 2>/dev/null); R="$RUNNER_TEMP/deep.json"
python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq.json" --execroot="$E" --out="$R" | tee -a "$GITHUB_STEP_SUMMARY"
bazel shutdown; cd "$GITHUB_WORKSPACE"
timeout 900 python3 "$REPLAY" run --name deep-600 --requests="$R" --execroot="$E" --flag=--worker-timing --rounds=6 \
  --arm base="$TOOLS/base.aot" --arm h3="$TOOLS/h3.aot" --arm h5="$TOOLS/h5.aot" --arm h1235="$TOOLS/h1235.aot"
cd "$BASE" && git apply "$HEAD/.optlab/patches/h1235.patch" && cd rules_dart && say "tests with all of them"
bazel test --noshow_progress --keep_going -- $(bazel query --noshow_progress 'filter("analy|worker|summary|format_runner", tests(//dart/private/tools:all + //dart/tests/analyzer_summary_fixture/... + //dart/tests:all))' 2>/dev/null | head -90) 2>&1 | tail -45 | tee -a "$GITHUB_STEP_SUMMARY"
