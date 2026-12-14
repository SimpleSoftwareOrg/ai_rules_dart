#!/usr/bin/env bash
# L2 run 1: what the worker of the analyzer tool spends its time on, and the first fixes of it.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
ASPECT=(--aspects=//dart:analyze.bzl%dart_analyze)
cd "$BASE/rules_dart"
say "## Cold build of the tool"
bazel build --noshow_progress --profile="$OUT/tool.profile.gz" //dart/private/tools:analyzer_summary 2>&1 | tail -3
profile_table "$OUT/tool.profile.gz"
build_tool base
build_tool h1 h1
build_tool h2 h2
build_tool h12 h12
cd "$BASE/rules_dart"
T=(//dart/private/tools/... //dart/lints/... //dart/guard/...)
say "## Corpus: rules_dart's own tools"
bazel build --noshow_progress -k "${ASPECT[@]}" --output_groups=dart_analyze --profile="$OUT/corpus.profile.gz" "${T[@]}" 2>&1 | tail -5
profile_table "$OUT/corpus.profile.gz"
bazel aquery --noshow_progress "${ASPECT[@]}" --include_param_files --output=jsonproto "mnemonic('DartAnaly.*', deps(set(${T[*]})))" > "$RUNNER_TEMP/aq.json" 2> "$RUNNER_TEMP/aq.err" || { tail -5 "$RUNNER_TEMP/aq.err"; exit 1; }
ls -la "$RUNNER_TEMP/aq.json"
X=$(bazel info execution_root 2>/dev/null); R="$RUNNER_TEMP/requests.json"
python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq.json" --execroot="$X" --out="$R" | tee -a "$GITHUB_STEP_SUMMARY"
bazel shutdown
cd "$GITHUB_WORKSPACE"
python3 "$REPLAY" run --name all --requests="$R" --execroot="$X" --flag=--worker-timing --rounds=6 \
  --arm base="$TOOLS/base.aot" --arm h1="$TOOLS/h1.aot" --arm h2="$TOOLS/h2.aot" --arm h12="$TOOLS/h12.aot" --arm trim="$TOOLS/base.aot" \
  --drop 'trim=dart_sdk.*/(lib/.*|bin/(dart|dartvm|snapshots/.*|resources/.*|utils/.*))$'
sudo apt-get install -y -qq "linux-tools-$(uname -r)" > /dev/null 2>&1 || sudo apt-get install -y -qq linux-tools-azure > /dev/null 2>&1 || true
sudo sysctl -q kernel.perf_event_paranoid=-1 kernel.kptr_restrict=0 || true
perf --version || exit 0
python3 "$REPLAY" perf --name perf-summary --requests="$R" --execroot="$X" --arm p="$TOOLS/base.aot" --mnemonics 'DartAnalyzerSummary(Big)?' || true
python3 "$REPLAY" perf --name perf-analyze --requests="$R" --execroot="$X" --arm p="$TOOLS/base.aot" --mnemonics 'DartAnalyze(Big)?' || true
