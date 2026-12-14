#!/usr/bin/env bash
# L2: the format check's worker. fa: AOT snapshot instead of JIT kernel; fd: knows a clean file by the digest Bazel sent, not its text; fad: both.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
FL="$HEAD/.optlab/flow.py"
arm base; arm fa fa; arm fd fd; arm fad fad
for a in base fa fd fad; do
  (cd "$GITHUB_WORKSPACE/arm-$a/rules_dart" && bazel build --noshow_progress --profile="$OUT/tool-$a.gz" //dart/private/tools:format_runner 2>&1 | grep -E 'ERROR|Elapsed|format_runner' ; ls -l bazel-bin/dart/private/tools/ | grep format_runner; cp -L bazel-bin/dart/private/tools/format_runner.$([[ $a = fa* ]] && echo aot || echo dill) "$TOOLS/$a.tool"; chmod u+w "$TOOLS/$a.tool")
  say "tool $a: $(stat -c %s "$TOOLS/$a.tool") bytes"; profile_table "$OUT/tool-$a.gz"
  (cd "$GITHUB_WORKSPACE/arm-$a/rules_dart" && [ "$a" = base ] || bazel shutdown)
done
cd "$GITHUB_WORKSPACE/arm-base/rules_dart"
A=(--aspects=//dart:analyze.bzl%dart_analyze --output_groups=dart_format); T='//dart/...'
bazel build --noshow_progress -k "${A[@]}" "$T" 2>&1 | tail -4
bazel aquery --noshow_progress "${A[@]}" --include_param_files --output=jsonproto "mnemonic('DartFormat', deps($T))" > "$RUNNER_TEMP/aq.json" 2> "$RUNNER_TEMP/aq.err" || { tail -5 "$RUNNER_TEMP/aq.err"; exit 1; }
X=$(bazel info execution_root 2>/dev/null); R="$RUNNER_TEMP/fmt.json"
python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq.json" --execroot="$X" --out="$R" --mnemonics=DartFormat | tee -a "$GITHUB_STEP_SUMMARY"
bazel shutdown
RT=$(python3 -c "import json,sys; print(json.load(open('$R'))[0]['launch'][0])"); AR="$(dirname "$RT")/dartaotruntime"; ls -l "$X/$AR"
cd "$GITHUB_WORKSPACE"
ARM=(--arm "base=$RT::$TOOLS/base.tool" --arm "fa=$AR::$TOOLS/fa.tool" --arm "fd=$RT::$TOOLS/fd.tool" --arm "fad=$AR::$TOOLS/fad.tool")
python3 "$REPLAY" run --name format-all --requests="$R" --execroot="$X" --rounds=10 --again=1 "${ARM[@]}"
python3 "$REPLAY" run --name format-first-request --requests="$R" --execroot="$X" --rounds=10 --limit=1 "${ARM[@]}"
# The same through Bazel: the tests of the tools edited, their format check alone, with a fresh server and workers, then with warm ones.
export RULES= GROUPS_=dart_format TARGETS=//dart/private/tools:all TOUCH='dart/private/tools/*_test.dart'
W=(base="$GITHUB_WORKSPACE/arm-base/rules_dart" fa="$GITHUB_WORKSPACE/arm-fa/rules_dart" fad="$GITHUB_WORKSPACE/arm-fad/rules_dart")
say "$(ls $GITHUB_WORKSPACE/arm-base/rules_dart/dart/private/tools/*_test.dart | wc -l) test files, $(cat $GITHUB_WORKSPACE/arm-base/rules_dart/dart/private/tools/*_test.dart | wc -l) lines"
python3 "$FL" format-cold cold-touch 8 "${W[@]}"
python3 "$FL" format-warm warm-touch 10 "${W[@]}"
for a in fa fad; do
  say "tests of $a"
  (cd "$GITHUB_WORKSPACE/arm-$a/rules_dart" && git checkout -q -- dart/private/tools/*_test.dart; bazel test --noshow_progress --keep_going -- //dart/private/tools:format_runner_test $(bazel query --noshow_progress 'filter("format|analyze_aspect|worker", tests(//dart/tests:all))' 2>/dev/null | head -60) 2>&1 | tail -30; bazel shutdown) | tee -a "$GITHUB_STEP_SUMMARY" || true
done
