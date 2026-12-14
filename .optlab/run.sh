#!/usr/bin/env bash
# L2, aspect cost 1 of 2: analysis time and heap of what the aspect registers for every target.
# s1: summary actions without the SDK files an AOT tool does not read; s3: the fix action in an aspect only dart_fix applies.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export ARMS="base s1 s3"
arm base; arm s1 s1; arm s3 s3
gen big --libraries=2000 --shape=deep
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze,+dart_format)
for a in $ARMS; do (cd "$W/$a-big" && for i in 1 2; do bazel --host_jvm_args=-Xmx2500m build --nobuild --noshow_progress --define=bench_salt=s$i "${X[@]}" //... 2>&1 | tail -3; done); done
BUDGET=330 python3 "$F" analysis-2000 analysis 12 base="$W/base-big" s1="$W/s1-big" s3="$W/s3-big"
for a in $ARMS; do (cd "$W/$a-big" && bazel --host_jvm_args=-Xmx2500m aquery --noshow_progress "${X[@]}" --output=summary '//...' > "$OUT/actions-$a.txt" 2>/dev/null || true
  say "$a: $(grep -E 'total|DartFix|DartAnaly|DartFormat|FileWrite|TemplateExpand' "$OUT/actions-$a.txt" | tr -s ' \n' ' ')"; bazel shutdown); done
