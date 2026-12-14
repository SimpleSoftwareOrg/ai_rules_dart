#!/usr/bin/env bash
# L2 clean-up: placement code of project_staging.bzl that only its own test called. Same actions before and after, tests green.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
T='//dart/tests:all + //dart/tests/pc_fixture:all + //dart/tests/corpus:all + //dart/tests/format_run_fixture:all'
for a in "$BASE" "$HEAD"; do
  n=$(basename "$a"); cd "$a/rules_dart"
  # Everything those rules register: command lines, inputs and the text of every written file.
  Q="$(bazel query --noshow_progress "kind('(dart_format|dart_js_binary|dart_wasm_binary) rule', $T)" 2> "$OUT/query-$n.err" || true)"
  say "$n: $(echo "$Q" | wc -l) targets: $(echo $Q | head -c 600)"
  bazel aquery --noshow_progress --include_param_files --include_file_write_contents --output=text "set($(echo $Q))" 2> "$OUT/aquery-$n.err" | sed -E 's/ActionKey: .*//' > "$OUT/aquery-$n.txt" || tail -5 "$OUT/aquery-$n.err"
  say "$n: $(grep -c '^action ' "$OUT/aquery-$n.txt") actions, sha256 $(sha256sum < "$OUT/aquery-$n.txt" | head -c 16)"
done
diff "$OUT/aquery-base.txt" "$OUT/aquery-head.txt" | head -40 | tee -a "$GITHUB_STEP_SUMMARY" || true
cd "$HEAD/rules_dart"
bazel test --noshow_progress --keep_going $(bazel query --noshow_progress "filter('staging|format|web|layout|analy|fix', tests($T))" 2>/dev/null) 2>&1 | tail -70 | tee -a "$GITHUB_STEP_SUMMARY"
wc -l "$BASE"/rules_dart/dart/private/{project_staging,analyze_targets}.bzl "$HEAD"/rules_dart/dart/private/{project_staging,analyze_targets}.bzl "$BASE"/rules_dart/dart/tests/project_staging_test.bzl "$HEAD"/rules_dart/dart/tests/project_staging_test.bzl
# The vendored linter as a whole: what the tool costs with and without its rules (nolint is no proposal, only the size of the cost).
(cd "$HEAD/rules_dart" && bazel shutdown)
build_tool base; build_tool nolint nolint
(cd "$BASE/rules_dart" && bazel build --noshow_progress //dart/private/tools:analyzer_summary 2>&1 | tail -1)
for a in base nolint base nolint base nolint; do
  cd "$BASE"; [ $a = nolint ] && git apply "$HEAD/.optlab/patches/nolint.patch"
  (cd rules_dart && echo "// $RANDOM$RANDOM" >> dart/private/tools/analyzer_summary.dart && bazel build --noshow_progress --profile="$RUNNER_TEMP/p.gz" //dart/private/tools:analyzer_summary > /dev/null 2>&1; say "compile, $a"; profile_table "$RUNNER_TEMP/p.gz" | grep -E 'DartKernel|DartCompile')
  git checkout -q -- .
done
RT=$(ls "$(cd rules_dart && bazel info output_base 2>/dev/null)"/external/*sdk*/bin/dartaotruntime | head -1); ls -l "$TOOLS"; gzip -9kf "$TOOLS"/*.aot; say "$(cd "$TOOLS" && wc -c *.aot *.gz | tr -s ' \n' ' ')"
for a in base nolint; do printf '%s\n' '#!/bin/bash' "\"$RT\" $TOOLS/$a.aot --persistent_worker < /dev/null" > "$TOOLS/start-$a"; chmod +x "$TOOLS/start-$a"; done
python3 "$AB" --name worker-start-without-the-vendored-rules --pairs 30 --warmup 3 --a "$TOOLS/start-base" --b "$TOOLS/start-nolint"
say "module archive: $(cd "$BASE" && git archive HEAD rules_dart | gzip -9 | wc -c) bytes, of it the linter $(cd "$BASE" && git archive HEAD rules_dart/third_party/dart_linter | gzip -9 | wc -c)"
