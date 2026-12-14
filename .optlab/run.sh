#!/usr/bin/env bash
# L2, aspect cost 2 of 2: s1 (summary actions without the SDK files an AOT tool does not read) when the actions run; the tests of s1 and s3.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export ARMS="base s1" GROUPS_=+dart_analyze COUNT="DartAnalyzerSummary DartAnalyze"
arm base; arm s1 s1; arm s13 s13
gen small --libraries=300 --shape=deep
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
for a in $ARMS; do (cd "$W/$a-small" && bazel --host_jvm_args=-Xmx2500m build --noshow_progress --profile="$OUT/cold-$a.gz" "${X[@]}" //... 2>&1 | grep -E 'ERROR|INFO'); say "cold, $a"; profile_table "$OUT/cold-$a.gz"; done
BUDGET=240 python3 "$F" touch-all-300 touch-all 8 base="$W/base-small" s1="$W/s1-small"
BUDGET=100 python3 "$F" restart-300 restart 6 base="$W/base-small" s1="$W/s1-small"
for a in $ARMS; do (cd "$W/$a-small" && bazel shutdown && cd bazel-bin && find . \( -name '*.sum' -o -name '*.summary.digest' -o -name '*.analyzed' \) | sort | xargs sha256sum) > "$OUT/outputs-$a.txt"; done
say "outputs: $(wc -l < "$OUT/outputs-base.txt") files, $(diff "$OUT/outputs-base.txt" "$OUT/outputs-s1.txt" | grep -c '^[<>]' || true) lines differ"
# Nothing undeclared is read: the same actions, each in a sandbox of its own.
(cd "$W/s1-small" && bazel clean && bazel build --noshow_progress --strategy=DartAnalyze=linux-sandbox --strategy=DartAnalyzerSummary=linux-sandbox "${X[@]}" //l0/... //l1/... 2>&1 | grep -E 'ERROR|error|INFO' | tail -8; bazel shutdown) | tee -a "$GITHUB_STEP_SUMMARY"
cd "$GITHUB_WORKSPACE/arm-s13/rules_dart"; say "tests of s1 and s3 together"
bazel test --noshow_progress --keep_going -- $(bazel query --noshow_progress 'filter("analy|aot_tools|fix", tests(//dart/tests/...) except attr(tags, "manual", tests(//dart/tests/...)))' 2>/dev/null | head -100) 2>&1 | grep -vE ' PASSED in ' | tail -40 | tee -a "$GITHUB_STEP_SUMMARY"
