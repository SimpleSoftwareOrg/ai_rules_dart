#!/usr/bin/env bash
# L2 run 2: what the aspect registers for every target. s1: summary actions without the SDK files an AOT tool does not read;
# s3: the fix action in an aspect only dart_fix applies.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export ARMS="base s1 s3"
arm base; arm s1 s1; arm s3 s3
gen big --libraries=2000 --shape=deep
gen small --libraries=600 --shape=deep --lines=60000
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze,+dart_format)
for a in $ARMS; do (cd "$W/$a-big" && for i in 1 2; do bazel --host_jvm_args=-Xmx2500m build --nobuild --noshow_progress --define=bench_salt=s$i "${X[@]}" //... 2>&1 | tail -3; done); done
python3 "$F" analysis-2000 analysis 10 base="$W/base-big" s1="$W/s1-big" s3="$W/s3-big"
say "actions registered for //l1/p1_0 with its closure:"
for a in $ARMS; do (cd "$W/$a-big" && say "$a: $(bazel aquery --noshow_progress "${X[@]}" --output=summary 'deps(//l5/...)' 2>/dev/null | grep -E 'DartFix|DartAnaly|DartFormat|FileWrite|total' | tr '\n' ' ')"; bazel shutdown); done
export GROUPS_=+dart_analyze
for a in base s1; do (cd "$W/$a-small" && bazel --host_jvm_args=-Xmx2500m build --noshow_progress --profile="$OUT/cold-$a.gz" "${X[0]}" --output_groups=+dart_analyze //... 2>&1 | tail -4); say "cold $a"; profile_table "$OUT/cold-$a.gz"; done
python3 "$F" restart-600 restart 7 base="$W/base-small" s1="$W/s1-small"
python3 "$F" touch-all-600 touch-all 7 base="$W/base-small" s1="$W/s1-small"
python3 "$F" noop-600 noop 7 base="$W/base-small" s1="$W/s1-small"
# The same files come out, and nothing undeclared is read: the s1 actions once more, each in a sandbox of its own.
for a in base s1; do (cd "$W/$a-small" && bazel shutdown && (cd bazel-bin && find . \( -name '*.sum' -o -name '*.summary.digest' -o -name '*.summary.unused_inputs' -o -name '*.analyzed' \) | sort | xargs sha256sum) > "$OUT/outputs-$a.txt"); done
say "outputs: $(wc -l < "$OUT/outputs-base.txt") files, $(diff "$OUT/outputs-base.txt" "$OUT/outputs-s1.txt" | grep -c '^[<>]' || true) lines differ"
(cd "$W/s1-small" && echo "// sandbox" >> l1/p1_0/lib/x.dart && bazel build --noshow_progress --strategy=DartAnalyze=linux-sandbox --strategy=DartAnalyzerSummary=linux-sandbox "${X[0]}" --output_groups=+dart_analyze --disk_cache= --define=x=1 //l0/... //l1/... 2>&1 | tail -5) | tee -a "$GITHUB_STEP_SUMMARY"
for a in s1 s3; do
  say "tests of $a"
  (cd "$GITHUB_WORKSPACE/arm-$a/rules_dart" && bazel test --noshow_progress --keep_going -- $(bazel query --noshow_progress 'filter("analy|aot_tools|fix", tests(//dart/tests:all))' 2>/dev/null | head -80) 2>&1 | tail -25; bazel shutdown) | tee -a "$GITHUB_STEP_SUMMARY" || true
done
