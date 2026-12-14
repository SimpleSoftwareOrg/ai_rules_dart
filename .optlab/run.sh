#!/usr/bin/env bash
# L2: the analyzer worker resolves the links above a path once per request (links), through Bazel, on 300 libraries of one file.
# all: with the smaller changes too (patches/all.patch). Every timed build starts from a copy of a cache that holds the tools.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export GROUPS_=+dart_analyze
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
arm all all
declare -A RULESDIR=([base]="$BASE/rules_dart" [links]="$HEAD/rules_dart" [all]="$GITHUB_WORKSPACE/arm-all/rules_dart")
B() { bazel --host_jvm_args=-Xmx2500m "$@"; }
for a in base links all; do
  D="$W/$a"; python3 "$HEAD/.optlab/gen_l1.py" "$D" "${RULESDIR[$a]}" --layers 15
  (cd "$D"; B build --noshow_progress --disk_cache="$D.cache" "${X[@]}" //l0/p0_0 2>&1 | grep -E 'ERROR|processes'; B clean 2> /dev/null; du -sh "$D.cache")
done
export FLAGS="--disk_cache={ws}.run"
BUDGET=450 python3 "$F" clean-lint-300 clean 8 base="$W/base" links="$W/links" all="$W/all"
for a in base links all; do (cd "$W/$a"; B build --noshow_progress --disk_cache="$W/$a.run" --remote_download_outputs=all "${X[@]}" //... 2>&1 | grep -E 'ERROR|processes'
  cd bazel-bin; find . \( -name '*.sum' -o -name '*.summary.digest' -o -name '*.unused_inputs' -o -name '*.analyzed' \) | sort | xargs sha256sum > "$OUT/outputs-$a.txt"); done
for a in links all; do say "outputs of $a: $(wc -l < "$OUT/outputs-base.txt") files ($(grep -c '\.sum$' "$OUT/outputs-base.txt") summaries), $(diff "$OUT/outputs-base.txt" "$OUT/outputs-$a.txt" | grep -c '^[<>]' || true) lines differ"; done
EDIT=l0/p0_0/lib/x.dart BUDGET=80 python3 "$F" api-edit-300 api-edit 12 base="$W/base" links="$W/links" all="$W/all"
EDIT=l14/p14_0/lib/x.dart BUDGET=40 python3 "$F" leaf-edit-300 body-edit 12 base="$W/base" links="$W/links" all="$W/all"
for a in base links all; do (cd "$W/$a" && bazel shutdown); done
cd "$HEAD/rules_dart"; say "tests"
bazel test --noshow_progress --keep_going -- $(bazel query --noshow_progress 'filter("analy|worker|layout", tests(//dart/private/tools/...) except attr(tags, "manual", tests(//dart/private/tools/...)))' 2>/dev/null) $(bazel query --noshow_progress 'filter("analyze_|analyzer_", tests(//dart/tests/...) except attr(tags, "manual", tests(//dart/tests/...)))' 2>/dev/null | head -60) > "$OUT/tests.txt" 2>&1 || true
grep -E 'FAILED|^Executed|observed|^ +(info|warning|error) - .*(internal_member|obvious_local)' "$OUT/tests.txt" | cut -c1-300 | tail -30 | tee -a "$GITHUB_STEP_SUMMARY"
