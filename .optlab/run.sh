#!/usr/bin/env bash
# L2: the module a test links (dart.vm.product false) is registered by the aspect on the test's deps (asp, this branch), not by every
# library beside its own (two, the diff of issue 760). What do a workspace with tests, with both, and with binaries only register and pay?
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export GROUPS_=+dart_analyze
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
arm two two
declare -A RULESDIR=([base]="$BASE/rules_dart" [two]="$GITHUB_WORKSPACE/arm-two/rules_dart" [asp]="$HEAD/rules_dart")
declare -A SHAPE=([tests]="--tests 100" [both]="--tests 100 --bin" [bins]="--bin")
B() { local c=$1; shift; bazel --host_jvm_args=-Xmx2500m "$c" --experimental_record_metrics_for_all_mnemonics "$@"; }
# Smoke: the smallest workspace with a test and the two binaries, before anything is measured.
D="$W/smoke"; python3 "$HEAD/.optlab/gen_l1.py" "$D" "$HEAD/rules_dart" --layers 2 --tests 3 --bin
(cd "$D"; B test --noshow_progress --test_output=errors //... > "$OUT/smoke.log" 2>&1 || { tail -60 "$OUT/smoke.log" | cut -c1-600; exit 1; }; grep -E 'Executed|processes' "$OUT/smoke.log"; bazel shutdown)
# Counts: 200 libraries in 10 layers; a cold `bazel test //...`, then the lint of the same tree on top of it.
for s in both tests bins; do
  for a in base two asp; do
    D="$W/$a-$s"; python3 "$HEAD/.optlab/gen_l1.py" "$D" "${RULESDIR[$a]}" --layers 10 ${SHAPE[$s]}
    (cd "$D"; c=test; [ $s = bins ] && c=build
     B $c --noshow_progress --test_output=errors --build_event_json_file="$RUNNER_TEMP/t-$a.json" //... > "$OUT/$s-$a.log" 2>&1 || { say "$s $a: $c exit $?"; grep -E 'ERROR|FAILED' -A6 "$OUT/$s-$a.log" | cut -c1-500 | head -30; }
     B build --noshow_progress --build_event_json_file="$RUNNER_TEMP/l-$a.json" "${X[@]}" //... >> "$OUT/$s-$a.log" 2>&1 || say "$s $a: lint exit $?"
     grep -E 'Analyzed|processes|Elapsed|Executed' "$OUT/$s-$a.log" | sed "s/^/$s $a: /" | tee -a "$GITHUB_STEP_SUMMARY"
     find -L bazel-out/*/bin \( -name '*_test*.dill' -o -path '*/bin/bin/kernel.dill' -o -path '*/bin/bin/exe' \) -type f -not -path '*runfiles*' 2>/dev/null | while read -r f; do echo "$(sha256sum < "$f" | cut -c1-64) $(echo "$f" | sed -E 's#bazel-out/[^/]+/##')"; done | sort -u -k2 > "$OUT/prog-$a-$s.txt"
     bazel shutdown)
  done
  say "$s, a cold $([ $s = bins ] && echo build || echo test)"; python3 "$HEAD/.optlab/counts.py" base="$RUNNER_TEMP/t-base.json" two="$RUNNER_TEMP/t-two.json" asp="$RUNNER_TEMP/t-asp.json" | tee -a "$GITHUB_STEP_SUMMARY"
  say "$s, the lint on top"; python3 "$HEAD/.optlab/counts.py" base="$RUNNER_TEMP/l-base.json" two="$RUNNER_TEMP/l-two.json" asp="$RUNNER_TEMP/l-asp.json" | tee -a "$GITHUB_STEP_SUMMARY"
  for a in two asp; do say "$s $a: $(wc -l < "$OUT/prog-base-$s.txt") programs, $(diff "$OUT/prog-base-$s.txt" "$OUT/prog-$a-$s.txt" | grep -c '^[<>]' || true) lines differ from base"; done
done
# Analysis time and heap, 400 libraries, 100 tests; lint included.
for s in both tests bins; do
  for a in base two asp; do python3 "$HEAD/.optlab/gen_l1.py" "$W/$a-big-$s" "${RULESDIR[$a]}" --layers 20 ${SHAPE[$s]}; (cd "$W/$a-big-$s"; for i in 1 2; do B build --nobuild --noshow_progress --define=bench_salt=s$i "${X[@]}" //... > /dev/null 2>&1; done); done
  BUDGET=75 python3 "$F" "analysis-$s" analysis 12 base="$W/base-big-$s" two="$W/two-big-$s" asp="$W/asp-big-$s"
  for a in base two asp; do (cd "$W/$a-big-$s" && bazel shutdown); done
done
cd "$HEAD/rules_dart"; say "tests of the packages that name a module"
bazel test --noshow_progress --keep_going -- $(bazel query --noshow_progress 'filter("kernel|modular|layering|srcs_dir|link_modules|one_debug|executable_defines|test_runner|foreign_tool|build_content|jit_fallback", tests(//dart/...) except attr(tags, "manual", tests(//dart/...)))' 2>/dev/null) > "$OUT/tests.txt" 2>&1 || true
grep -E 'FAILED|^Executed|^ERROR|expected|observed' "$OUT/tests.txt" | cut -c1-300 | tail -50 | tee -a "$GITHUB_STEP_SUMMARY"
