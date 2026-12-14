#!/usr/bin/env bash
# L2 clean-up: placement code of project_staging.bzl that only its own test called. Same actions before and after, tests green.
set -euo pipefail
source "$HEAD/.optlab/lib.sh"
T='//dart/tests:all + //dart/tests/pc_fixture:all + //dart/tests/corpus:all + //dart/tests/format_run_fixture:all'
# The 62 actions of those rules are equal on both sides (run 49390777433). The same tests on both sides: some targets are fixtures
# that are meant to fail, so what counts is that the two lists are equal.
for a in "$BASE" "$HEAD"; do
  n=$(basename "$a"); cd "$a/rules_dart"
  bazel test --noshow_progress --keep_going $(bazel query --noshow_progress "filter('staging|format|web|layout|analy|fix', tests($T))" 2>/dev/null) > "$OUT/tests-$n.txt" 2>&1 || true
  grep -oE '^//[^ ]+ +(\(cached\) )?(PASSED|FAILED TO BUILD|FAILED|NO STATUS)' "$OUT/tests-$n.txt" | tr -s ' ' | sort > "$OUT/status-$n.txt"; say "$n: $(grep -E '^Executed' "$OUT/tests-$n.txt")"; grep -v PASSED "$OUT/status-$n.txt" | tee -a "$GITHUB_STEP_SUMMARY" || true
  bazel shutdown
done
diff "$OUT/status-base.txt" "$OUT/status-head.txt" | tee -a "$GITHUB_STEP_SUMMARY" && say "the same status on both sides" || true
wc -l "$BASE"/rules_dart/dart/private/{project_staging,analyze_targets}.bzl "$HEAD"/rules_dart/dart/private/{project_staging,analyze_targets}.bzl "$BASE"/rules_dart/dart/tests/project_staging_test.bzl "$HEAD"/rules_dart/dart/tests/project_staging_test.bzl
# The vendored linter as a whole: what the tool costs with and without its rules (nolint is no proposal, only the size of the cost).
build_tool base; build_tool nolint nolint
(cd "$BASE/rules_dart" && bazel build --noshow_progress //dart/private/tools:analyzer_summary 2>&1 | tail -1)
for a in base nolint base nolint base nolint; do
  cd "$BASE"; [ $a = nolint ] && git apply "$HEAD/.optlab/patches/nolint.patch"
  (cd rules_dart && echo "// $RANDOM$RANDOM" >> dart/private/tools/analyzer_summary.dart && bazel build --noshow_progress --profile="$RUNNER_TEMP/p.gz" //dart/private/tools:analyzer_summary > /dev/null 2>&1; say "compile, $a"; profile_table "$RUNNER_TEMP/p.gz" | grep -E 'DartKernel|DartCompile' || true)
  git checkout -q -- .
done
RT=$(ls "$(cd rules_dart && bazel info output_base 2>/dev/null)"/external/*sdk*/bin/dartaotruntime | head -1); ls -l "$TOOLS"; gzip -9kf "$TOOLS"/*.aot; say "$(cd "$TOOLS" && wc -c *.aot *.gz | tr -s ' \n' ' ')"
for a in base nolint; do printf '%s\n' '#!/bin/bash' "\"$RT\" $TOOLS/$a.aot --persistent_worker < /dev/null" > "$TOOLS/start-$a"; chmod +x "$TOOLS/start-$a"; done
python3 "$AB" --name worker-start-without-the-vendored-rules --pairs 30 --warmup 3 --a "$TOOLS/start-base" --b "$TOOLS/start-nolint"
say "module archive: $(cd "$BASE" && git archive HEAD rules_dart | gzip -9 | wc -c) bytes, of it the linter $(cd "$BASE" && git archive HEAD rules_dart/third_party/dart_linter | gzip -9 | wc -c)"
