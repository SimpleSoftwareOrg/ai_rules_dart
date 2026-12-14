#!/usr/bin/env bash
# L2: one configuration for libraries and tests, on a main that has #361. This branch: `vm_product` False by default, True on the `deps` of a
# binary that links modules (the patch of lane L1, with the public executable transition left at True). What do binaries pay for it?
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
F="$HEAD/.optlab/flow.py"; W="$RUNNER_TEMP/ws"; export GROUPS_=+dart_analyze COUNT="DartAnalyzerSummary DartKernel"
X=(--aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze)
declare -A RULESDIR=([base]="$BASE/rules_dart" [one]="$HEAD/rules_dart")
declare -A SHAPE=([bins]="--bin" [tests]="--tests 100" [both]="--tests 100 --bin")
# 200 libraries in 10 layers. bins: a kernel and an exe binary over all of them; tests: 100 tests, also with a generated file as `data`.
for s in bins tests both; do
  for a in base one; do
    D="$W/$a-$s"; python3 "$HEAD/.optlab/gen_l1.py" "$D" "${RULESDIR[$a]}" --layers 10 ${SHAPE[$s]}
    if [ $s = both ]; then  # generated data of every test and a native asset of a library below everything
      mkdir -p "$D/gen"; cat > "$D/gen/BUILD.bazel" <<'PY'
load("@rules_dart//dart:defs.bzl", "dart_code_asset")
genrule(name = "data", outs = ["data.txt"], cmd = "echo x > $@", visibility = ["//visibility:public"])
genrule(name = "native", outs = ["libnative.so"], cmd = "echo x > $@")
dart_code_asset(name = "asset", asset_id = "package:p0_0/native.dart", prebuilt = ":native", visibility = ["//visibility:public"])
PY
      for f in $(grep -l 'dart_test(' "$D"/l*/*/BUILD.bazel); do sed -i 's#^dart_test(#dart_test(data = ["//gen:data"], #' "$f"; done
    fi
    (cd "$D" && bazel --host_jvm_args=-Xmx2500m build --noshow_progress --build_event_json_file="$RUNNER_TEMP/$a-$s.json" "${X[@]}" //... 2>&1 | grep -E 'ERROR|INFO: (Analyzed|[0-9]+ proc|Elapsed)' | sed "s/^/$s, $a: /") | tee -a "$GITHUB_STEP_SUMMARY"
    if [ $s = both ]; then  # analysis only: how often is native code below the libraries configured
      sed -i 's#name = "p0_0", #name = "p0_0", code_assets = ["//gen:asset"], #' "$D/l0/p0_0/BUILD.bazel"
      say "both, $a: genrule actions $( (cd "$D" && bazel aquery --noshow_progress 'mnemonic("Genrule", deps(//...))' 2> "$OUT/aq-$a.err" || true) | grep -c '^action' || true) (data and native, each once is 2)"; tail -2 "$OUT/aq-$a.err"
    fi
    (cd "$D" && find -L bazel-out/*/bin -path '*fastbuild*' \( -name '*_test*.dill' -o -path '*/bin/bin/kernel.dill' -o -path '*/bin/bin/exe' \) -type f -not -path '*runfiles*' 2>/dev/null | sort | while read -r f; do echo "$(sha256sum < "$f" | cut -c1-64) $(echo "$f" | sed -E 's#bazel-out/[^/]+/##')"; done | sort -u -k2) > "$OUT/prog-$a-$s.txt"
    [ $s = bins ] || (cd "$D" && bazel shutdown)
  done
  say "$s"; python3 "$HEAD/.optlab/counts.py" base="$RUNNER_TEMP/base-$s.json" one="$RUNNER_TEMP/one-$s.json" | tee -a "$GITHUB_STEP_SUMMARY"
  say "$s: $(wc -l < "$OUT/prog-base-$s.txt") programs, $(diff "$OUT/prog-base-$s.txt" "$OUT/prog-one-$s.txt" | grep -c '^[<>]' || true) lines differ"
  if [ $s = bins ]; then BUDGET=330 python3 "$F" clean-bins clean 6 base="$W/base-bins" one="$W/one-bins"; for a in base one; do (cd "$W/$a-bins" && bazel shutdown); done; fi
done
cd "$HEAD/rules_dart"; say "tests of the branch"
bazel test --noshow_progress --keep_going -- $(bazel query --noshow_progress 'filter("kernel|link|binary|product|config|test_rule|defines|code_asset", tests(//dart/tests/...))' 2>/dev/null | head -170) 2>&1 | grep -vE ' PASSED in ' | tail -40 | tee -a "$GITHUB_STEP_SUMMARY"
