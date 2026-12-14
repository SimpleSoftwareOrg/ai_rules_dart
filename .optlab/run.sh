#!/usr/bin/env bash
# L2: the analyzer tool's worker on a deep graph, request by request. h1: no second parse for `part of`; h2: no symlink walk per
# declared summary; h3: no pruning of a tree it has just laid out; h5: keeps what a dependency summary holds by its digest; h1235: all.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
export ARMS=base
arm base
build_tool base; build_tool h1235 h1235
(cd "$BASE/rules_dart" && bazel shutdown)
gen deep --libraries=200 --shape=deep
cd "$RUNNER_TEMP/ws/base-deep"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
bazel --host_jvm_args=-Xmx2500m build --noshow_progress --profile="$OUT/deep.gz" "${X[@]}" //... 2>&1 | grep -E "ERROR|INFO"; profile_table "$OUT/deep.gz"
bazel aquery --noshow_progress "${X[@]}" --include_param_files --output=jsonproto //... > "$RUNNER_TEMP/aq.json" 2> "$RUNNER_TEMP/aq.err" || { tail -5 "$RUNNER_TEMP/aq.err"; exit 1; }
E=$(bazel info execution_root 2>/dev/null); R="$RUNNER_TEMP/deep.json"
python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq.json" --execroot="$E" --out="$R" | tee -a "$GITHUB_STEP_SUMMARY"
bazel shutdown; cd "$GITHUB_WORKSPACE"
ARM=(); for a in base h1235; do [ -f "$TOOLS/$a.aot" ] && ARM+=(--arm "$a=$TOOLS/$a.aot") || true; done
python3 "$REPLAY" run --name deep-200 --requests="$R" --execroot="$E" --flag=--worker-timing --rounds=10 --budget=480 "${ARM[@]}"
arm h1235 h1235  # its 48 tests passed in run 49387826501; here only its own lint
(cd arm-h1235/rules_dart && bazel build --noshow_progress --keep_going //dart/private/tools:all > "$OUT/lint.txt" 2>&1 || true; grep -E 'invalid_use_of_internal|unused_import|^ERROR|^INFO: Build' "$OUT/lint.txt" | cut -c1-400 | head -12 || true; bazel shutdown) | tee -a "$GITHUB_STEP_SUMMARY"
sudo apt-get install -y -qq "linux-tools-$(uname -r)" > /dev/null 2>&1 || true
sudo sysctl -q kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0 || true
perf --version || exit 0
python3 "$REPLAY" perf --name perf-summary --requests="$R" --execroot="$E" --arm p="$TOOLS/base.aot" --mnemonics 'DartAnalyzerSummary(Big)?' || true
python3 "$REPLAY" perf --name perf-analyze --requests="$R" --execroot="$E" --arm p="$TOOLS/base.aot" --mnemonics 'DartAnalyze(Big)?' || true
