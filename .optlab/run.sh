#!/usr/bin/env bash
# L2: the format check's worker. fa: AOT snapshot instead of JIT kernel; fd: knows a clean file by the digest Bazel sent, not its text; fad: both.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
FL="$HEAD/.optlab/flow.py"
cd "$BASE/rules_dart"
for a in base fa fd fad; do
  [ $a = base ] || git -C "$BASE" apply "$HEAD/.optlab/patches/$a.patch"
  bazel build --noshow_progress --profile="$OUT/tool-$a.gz" //dart/private/tools:format_runner > "$OUT/build-$a.txt" 2>&1 || { grep -vE '^(INFO|Loading|Analyzing)' "$OUT/build-$a.txt" | cut -c1-600 | head -40; exit 1; }
  case $a in fa|fad) x=aot;; *) x=dill;; esac
  cp -L "bazel-bin/dart/private/tools/format_runner.$x" "$TOOLS/$a.tool"; chmod u+w "$TOOLS/$a.tool"; git -C "$BASE" checkout -q -- .
  say "tool $a: $(stat -c %s "$TOOLS/$a.tool") bytes"; profile_table "$OUT/tool-$a.gz" | grep -E 'DartKernel|DartCompile' || true
done
A=(--aspects=//dart:analyze.bzl%dart_analyze --output_groups=dart_format); T='//dart/...'
bazel build --noshow_progress -k "${A[@]}" "$T" 2>&1 | grep -E 'ERROR|INFO' | tail -6 || true
bazel aquery --noshow_progress "${A[@]}" --include_param_files --output=jsonproto "$T" > "$RUNNER_TEMP/aq.json" 2> "$RUNNER_TEMP/aq.err" || { tail -5 "$RUNNER_TEMP/aq.err"; exit 1; }
X=$(bazel info execution_root 2>/dev/null); R="$RUNNER_TEMP/fmt.json"
python3 "$REPLAY" capture --aquery="$RUNNER_TEMP/aq.json" --execroot="$X" --out="$R" --mnemonics=DartFormat | tee -a "$GITHUB_STEP_SUMMARY"
bazel shutdown
RT=$(python3 -c "import json; print(json.load(open('$R'))[0]['launch'][0])"); AR="$(dirname "$RT")/dartaotruntime"; ls -l "$X/$AR"
cd "$GITHUB_WORKSPACE"
ARM=(--arm "base=$RT::$TOOLS/base.tool" --arm "fa=$AR::$TOOLS/fa.tool" --arm "fd=$RT::$TOOLS/fd.tool" --arm "fad=$AR::$TOOLS/fad.tool")
python3 "$REPLAY" run --name format-all --requests="$R" --execroot="$X" --rounds=10 --budget=200 --again=1 "${ARM[@]}"
python3 "$REPLAY" run --name format-first-request --requests="$R" --execroot="$X" --rounds=10 --budget=60 --limit=1 "${ARM[@]}"
# The same through Bazel: the tests of the tools edited, their format check alone, with a fresh server and workers, then with warm ones.
arm base; arm fad fad
export RULES= GROUPS_=dart_format TARGETS=//dart/private/tools:all TOUCH='dart/private/tools/*_test.dart' COUNT=DartFormat
W=(base="$GITHUB_WORKSPACE/arm-base/rules_dart" fad="$GITHUB_WORKSPACE/arm-fad/rules_dart")
say "$(ls arm-base/rules_dart/dart/private/tools/*_test.dart | wc -l) test files, $(cat arm-base/rules_dart/dart/private/tools/*_test.dart | wc -l) lines"
BUDGET=150 python3 "$FL" format-cold cold-touch 6 "${W[@]}"
BUDGET=60 python3 "$FL" format-warm warm-touch 10 "${W[@]}"
cd arm-fad/rules_dart; git checkout -q -- dart/private/tools; say "tests of fad"
bazel test --noshow_progress --keep_going -- //dart/private/tools:format_runner_test $(bazel query --noshow_progress 'filter("format|analyze_aspect", tests(//dart/tests/...) except attr(tags, "manual", tests(//dart/tests/...)))' 2>/dev/null | head -60) 2>&1 | grep -vE ' PASSED in ' | tail -30 | tee -a "$GITHUB_STEP_SUMMARY"
