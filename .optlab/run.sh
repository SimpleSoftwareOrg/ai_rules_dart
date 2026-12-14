#!/usr/bin/env bash
# The test runner reads the suite's @Tags off the test's main itself, instead of one build action and one more tool per flutter_test.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY"
. "$L/sections.sh"
say() { tee -a "$S"; }
check() {
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  local v r; for v in a b; do
    r="$BASE"; [ $v = b ] && r="$HEAD"; python3 "$L/gen.py" "$T/ws_$v" "$r" --packages 48 --files 5
    cd "$T/ws_$v"
    { echo "@Tags(['slow', 'ui'])"; echo "library;"; cat packages/pkg0/test/a_test.dart; } > "$T/t"; cp "$T/t" packages/pkg0/test/a_test.dart
    last 1 bazel build --nobuild //packages/...
  done
}
first() {
  local v; for v in a b; do
    cd "$T/ws_$v"; last 3 bazel test --execution_log_json_file="$T/x.json" //packages/...; python3 "$L/count.py" "$v: first run of 48 tests" "$T/x.json" | say
    for t in slow 'ui && !slow' none; do
      bazel test --test_output=all --test_env="FLUTTER_TEST_TAGS=$t" //packages/pkg0:a_test > "$T/tag.txt" 2>&1 || true
      echo "$v: --test_env=FLUTTER_TEST_TAGS='$t': $(grep -iE 'tests? (passed|ran)|passed|no test|matched' "$T/tag.txt" | grep -v '^//\|^Exec' | head -2 | tr '\n' ' ' | cut -c1-200)" | say
    done
    bazel build --output_groups=test_library_tags //packages/pkg0:a_test > /dev/null 2>&1; echo "$v: the output group still holds $(cat bazel-bin/packages/pkg0/a_test.library_tags.json)" | say
    sed -i "s/@Tags(\['slow', 'ui'\])/@Tags(tags)/" packages/pkg0/test/a_test.dart
    bazel test --test_output=errors //packages/pkg0:a_test > "$T/bad.txt" 2>&1 || true
    echo "$v: an annotation that is no literal: $(grep -E 'extract_library_tags:|flutter_test runner:' "$T/bad.txt" | head -1 | cut -c1-260)" | say
    sed -i "s/@Tags(tags)/@Tags(['slow', 'ui'])/" packages/pkg0/test/a_test.dart; last 1 bazel test //packages/pkg0:a_test
  done
}
timing() {
  python3 "$AB" --name edit_of_a_test --pairs 12 --warmup 2 --prep-a "echo \"// \$RANDOM\" >> $T/ws_a/packages/pkg5/test/a_test.dart" --prep-b "echo \"// \$RANDOM\" >> $T/ws_b/packages/pkg5/test/a_test.dart" \
    --a "cd $T/ws_a && bazel test //packages/pkg5:a_test" --b "cd $T/ws_b && bazel test //packages/pkg5:a_test"
  python3 "$AB" --name first_run_of_48_tests --pairs 5 --warmup 0 --prep-a "cd $T/ws_a && bazel clean" --prep-b "cd $T/ws_b && bazel clean" \
    --a "cd $T/ws_a && bazel test //packages/..." --b "cd $T/ws_b && bazel test //packages/..."
  for v in a b; do (cd "$T/ws_$v" && bazel shutdown); done
}
covering() {
  cd "$HEAD/rules_flutter"
  last 40 bazel test --output_groups=-dart_analyze,-dart_format //flutter/tests:all //flutter/private/tools:all //tests/... --test_tag_filters=-manual --build_tests_only --keep_going --test_output=errors
}
smoke check
section first first
section covering covering
section timing timing first
finish
