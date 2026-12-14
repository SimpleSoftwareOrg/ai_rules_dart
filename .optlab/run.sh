#!/usr/bin/env bash
# L2: one configuration for libraries, their tests and their analysis, second run: more pairs of a clean lint. d1: `vm_product` is False by default, as tests need it, and a binary
# that links modules sets True on its deps; on main every dart_test moves its closure to a configuration of its own.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export ARMS="base d1" GROUPS_=+dart_analyze COUNT="DartAnalyzerSummary DartAnalyze DartKernel DartImportCheck" EDIT=l7/p7_0/lib/x.dart
arm base; arm d1 d1
gen g --libraries=200 --shape=deep
for a in $ARMS; do (cd "$W/$a-g" && bazel --host_jvm_args=-Xmx2500m build --noshow_progress "--aspects=@rules_dart//dart:analyze.bzl%dart_analyze" --output_groups=+dart_analyze //... 2>&1 | grep -E 'ERROR|INFO'); done
BUDGET=720 python3 "$F" clean-200 clean 6 base="$W/base-g" d1="$W/d1-g"
