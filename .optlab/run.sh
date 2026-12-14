#!/usr/bin/env bash
# L2: the analyzer worker without repeated work (links above a path resolved once per request, no second parse for `part of`, the
# contents of a dependency summary kept by digest, no pruning of a tree it has just laid out), through Bazel, on 300 libraries.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export GROUPS_=+dart_analyze
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
declare -A RULESDIR=([base]="$BASE/rules_dart" [fast]="$HEAD/rules_dart")
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
for a in base fast; do
  D="$W/$a"; python3 "$HEAD/.optlab/gen_l1.py" "$D" "${RULESDIR[$a]}" --layers 15
  (cd "$D"; B build --noshow_progress --disk_cache="$D.cache" "${X[@]}" //l0/p0_0 2>&1 | grep -E 'ERROR|processes'; B clean 2> /dev/null; du -sh "$D.cache")
done
FLAGS="--disk_cache={ws}.run" COUNT="DartAnalyzerSummary DartAnalyze" BUDGET=400 python3 "$F" clean-lint-300 clean 8 base="$W/base" fast="$W/fast"
for a in base fast; do (cd "$W/$a"; B build --noshow_progress --disk_cache="$W/$a.run" "${X[@]}" //... 2>&1 | grep -E 'ERROR|processes'
  cd bazel-bin; find . \( -name '*.sum' -o -name '*.summary.digest' -o -name '*.unused_inputs' -o -name '*.analyzed' \) | sort | xargs sha256sum > "$OUT/outputs-$a.txt"); done
say "outputs: $(wc -l < "$OUT/outputs-base.txt") files, $(diff "$OUT/outputs-base.txt" "$OUT/outputs-fast.txt" | grep -c '^[<>]' || true) lines differ"
EDIT=l0/p0_0/lib/x.dart BUDGET=110 python3 "$F" api-edit-300 api-edit 12 base="$W/base" fast="$W/fast"
EDIT=l14/p14_0/lib/x.dart BUDGET=60 python3 "$F" leaf-edit-300 body-edit 20 base="$W/base" fast="$W/fast"
for a in base fast; do (cd "$W/$a" && bazel shutdown); done
cd "$HEAD/rules_dart"; say "tests"
bazel test --noshow_progress --keep_going -- $(bazel query --noshow_progress 'filter("analy|worker|layout", tests(//dart/private/tools/...) except attr(tags, "manual", tests(//dart/private/tools/...)))' 2>/dev/null) $(bazel query --noshow_progress 'filter("analyze_|analyzer_", tests(//dart/tests/...) except attr(tags, "manual", tests(//dart/tests/...)))' 2>/dev/null | head -60) > "$OUT/tests.txt" 2>&1 || true
grep -E 'FAILED|^Executed|^ERROR|observed' "$OUT/tests.txt" | cut -c1-300 | tail -30 | tee -a "$GITHUB_STEP_SUMMARY"
