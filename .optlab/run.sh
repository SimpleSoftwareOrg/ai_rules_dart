#!/usr/bin/env bash
# L2: one configuration for libraries, their tests and their analysis. d1: `vm_product` is False by default, as tests need it, and a binary
# that links modules sets True on its deps; on main every dart_test moves its closure to a configuration of its own.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export ARMS="base d1" GROUPS_=+dart_analyze COUNT="DartAnalyzerSummary DartAnalyze DartKernel DartImportCheck" EDIT=l7/p7_0/lib/x.dart
arm base; arm d1 d1
gen g --libraries=300 --shape=deep
for a in $ARMS; do (cd "$W/$a-g" && ls l7 | head -3 && bazel --host_jvm_args=-Xmx2500m build --noshow_progress --profile="$OUT/cold-$a.gz" "--aspects=@rules_dart//dart:analyze.bzl%dart_analyze" --output_groups=+dart_analyze //... 2>&1 | tail -4); say "cold with tools, $a"; profile_table "$OUT/cold-$a.gz"; done
(cd "$W/base-g" && find -L bazel-out/*/bin -name '*.sum' -o -name '*.summary.digest' -o -name '*.kmod' -prune -o -name '*.analyzed' 2>/dev/null | grep -E '\.(sum|digest|analyzed)$' | xargs sha256sum | sed -E 's#bazel-out/([^/]+)/bin/#\1 #' | awk '{f[$3]=f[$3]" "$1; n[$3]++} END{for(k in n){split(f[k],x," "); if(n[k]==2){t++; if(x[1]==x[2])e++}} print t" outputs in two configurations, "e" of them byte-identical"}') | tee -a "$GITHUB_STEP_SUMMARY"
for a in $ARMS; do (cd "$W/$a-g" && for f in $(find -L bazel-out/*/bin/tests -name '*.dill' -type f | sort); do echo "$(sha256sum < "$f") $(echo "$f" | sed -E 's#bazel-out/[^/]+/##')"; done) > "$OUT/dills-$a.txt"; done
say "test dills: $(wc -l < "$OUT/dills-base.txt"), $(diff "$OUT/dills-base.txt" "$OUT/dills-d1.txt" | grep -c '^[<>]' || true) lines differ"
BUDGET=60 python3 "$F" api-edit api-edit 10 base="$W/base-g" d1="$W/d1-g"
BUDGET=60 python3 "$F" body-edit body-edit 10 base="$W/base-g" d1="$W/d1-g"
BUDGET=200 python3 "$F" clean-300 clean 6 base="$W/base-g" d1="$W/d1-g"
for a in $ARMS; do (cd "$W/$a-g" && bazel shutdown); done
cd "$GITHUB_WORKSPACE/arm-d1/rules_dart"; say "tests of d1 (the two that assert the old default are expected to fail)"
bazel test --noshow_progress --keep_going -- $(bazel query --noshow_progress 'filter("kernel|link|binary|product|config", tests(//dart/tests/...))' 2>/dev/null | head -150) 2>&1 | grep -vE ' PASSED in ' | tail -40 | tee -a "$GITHUB_STEP_SUMMARY"
