#!/usr/bin/env bash
# L2: a test no longer moves its closure to a configuration of its own, three ways, on a main with #361.
# fix: the setting's default becomes False, linking binaries set True, the package:test runner stays at False.
# two: no transition; a library registers a product and a test module, and only the one a program links is built.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export GROUPS_=+dart_analyze
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
arm fix fix
declare -A RULESDIR=([base]="$BASE/rules_dart" [fix]="$GITHUB_WORKSPACE/arm-fix/rules_dart" [two]="$HEAD/rules_dart")
declare -A SHAPE=([tests]="--tests 100" [both]="--tests 100 --bin" [bins]="--bin")
B() { local c=$1; shift; bazel --host_jvm_args=-Xmx2500m "$c" --experimental_record_metrics_for_all_mnemonics "$@"; }
# Counts: 200 libraries in 10 layers; a cold `bazel test //...`, then the lint of the same tree on top of it.
for s in both tests bins; do
  for a in base fix two; do
    D="$W/$a-$s"; python3 "$HEAD/.optlab/gen_l1.py" "$D" "${RULESDIR[$a]}" --layers 10 ${SHAPE[$s]}
    (cd "$D"; c=test; [ $s = bins ] && c=build
     B $c --noshow_progress --test_output=errors --build_event_json_file="$RUNNER_TEMP/t-$a.json" //... > "$OUT/$s-$a.log" 2>&1 || { say "$s $a: $c exit $?"; grep -E 'ERROR|FAILED' -A6 "$OUT/$s-$a.log" | cut -c1-500 | head -30; }
     B build --noshow_progress --build_event_json_file="$RUNNER_TEMP/l-$a.json" "${X[@]}" //... >> "$OUT/$s-$a.log" 2>&1 || say "$s $a: lint exit $?"
     grep -E 'Analyzed|processes|Elapsed|Executed' "$OUT/$s-$a.log" | sed "s/^/$s $a: /" | tee -a "$GITHUB_STEP_SUMMARY"
     find -L bazel-out/*/bin \( -name '*_test*.dill' -o -path '*/bin/bin/kernel.dill' -o -path '*/bin/bin/exe' \) -type f -not -path '*runfiles*' 2>/dev/null | while read -r f; do echo "$(sha256sum < "$f" | cut -c1-64) $(echo "$f" | sed -E 's#bazel-out/[^/]+/##')"; done | sort -u -k2 > "$OUT/prog-$a-$s.txt"
     bazel shutdown)
  done
  say "$s, a cold $([ $s = bins ] && echo build || echo test)"; python3 "$HEAD/.optlab/counts.py" base="$RUNNER_TEMP/t-base.json" fix="$RUNNER_TEMP/t-fix.json" two="$RUNNER_TEMP/t-two.json" | tee -a "$GITHUB_STEP_SUMMARY"
  say "$s, the lint on top"; python3 "$HEAD/.optlab/counts.py" base="$RUNNER_TEMP/l-base.json" fix="$RUNNER_TEMP/l-fix.json" two="$RUNNER_TEMP/l-two.json" | tee -a "$GITHUB_STEP_SUMMARY"
  for a in fix two; do say "$s $a: $(wc -l < "$OUT/prog-base-$s.txt") programs, $(diff "$OUT/prog-base-$s.txt" "$OUT/prog-$a-$s.txt" | grep -c '^[<>]' || true) lines differ from base"; done
done
# Analysis time and heap, 400 libraries, 100 tests; lint included.
for s in both tests bins; do
  for a in base fix two; do python3 "$HEAD/.optlab/gen_l1.py" "$W/$a-big-$s" "${RULESDIR[$a]}" --layers 20 ${SHAPE[$s]}; (cd "$W/$a-big-$s"; for i in 1 2; do B build --nobuild --noshow_progress --define=bench_salt=s$i "${X[@]}" //... > /dev/null 2>&1; done); done
  BUDGET=75 python3 "$F" "analysis-$s" analysis 12 base="$W/base-big-$s" fix="$W/fix-big-$s" two="$W/two-big-$s"
  for a in base fix two; do (cd "$W/$a-big-$s" && bazel shutdown); done
done
