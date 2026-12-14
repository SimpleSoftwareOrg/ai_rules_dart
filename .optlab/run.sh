#!/usr/bin/env bash
# L2: the analyzer tool's worker on a deep graph, request by request. h1: no second parse for `part of`; h2: no symlink walk per
# declared summary; h3: no pruning of a tree it has just laid out; h5: keeps what a dependency summary holds by its digest; h1235: all.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
export ARMS=base
arm base
for a in base h1 h2 h3 h5 h1235; do if [ $a = base ]; then build_tool base; else build_tool $a $a; fi; done
(cd "$BASE/rules_dart" && bazel shutdown)
gen deep --libraries=300 --shape=deep
cd "$RUNNER_TEMP/ws/base-deep"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
bazel --host_jvm_args=-Xmx2500m build --noshow_progress --profile="$OUT/deep.gz" "${X[@]}" //... 2>&1 | tail -4; profile_table "$OUT/deep.gz"
bazel aquery --noshow_progress "${X[@]}" --include_param_files --output=jsonproto //... > "$RUNNER_TEMP/aq.json" 2> "$RUNNER_TEMP/aq.err" || { tail -5 "$RUNNER_TEMP/aq.err"; exit 1; }
E=$(bazel info execution_root 2>/dev/null); R="$RUNNER_TEMP/deep.json"
python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq.json" --execroot="$E" --out="$R" | tee -a "$GITHUB_STEP_SUMMARY"
bazel shutdown; cd "$GITHUB_WORKSPACE"
ARM=(); for a in base h1 h2 h3 h5 h1235; do ARM+=(--arm "$a=$TOOLS/$a.aot"); done
python3 "$REPLAY" run --name deep-300 --requests="$R" --execroot="$E" --flag=--worker-timing --rounds=10 --budget=330 "${ARM[@]}"
sudo apt-get install -y -qq "linux-tools-$(uname -r)" > /dev/null 2>&1 || true
sudo sysctl -q kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0 || true
perf --version || exit 0
python3 "$REPLAY" perf --name perf-summary --requests="$R" --execroot="$E" --arm p="$TOOLS/base.aot" --mnemonics 'DartAnalyzerSummary(Big)?' || true
python3 "$REPLAY" perf --name perf-analyze --requests="$R" --execroot="$E" --arm p="$TOOLS/base.aot" --mnemonics 'DartAnalyze(Big)?' || true
