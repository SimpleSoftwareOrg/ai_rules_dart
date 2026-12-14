#!/usr/bin/env bash
# A flutter_test with its own defines: on main its whole closure compiles again; here a package of the hub drops the defines its closure does not read.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY"
. "$L/sections.sh"
say() { tee -a "$S"; }
check() {
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  local v r; for v in a b; do
    r="$BASE"; [ $v = b ] && r="$HEAD"; python3 "$L/gen.py" "$T/ws_$v" "$r" --packages 24 --files 5
    for i in $(seq 0 23); do
      cat >> "$T/ws_$v/packages/pkg$i/test/env_test.dart" <<P
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pkg$i/pkg$i.dart';

void main() {
  testWidgets('reads the define', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: W${i}x0(value: 1))));
    expect(find.byType(W${i}x0), findsOneWidget);
    expect(const String.fromEnvironment('API'), isNotEmpty);
  });
}
P
      cat >> "$T/ws_$v/packages/pkg$i/BUILD.bazel" <<P

flutter_test(
    name = "env_test",
    size = "small",
    defines = ["API=staging"],
    main = "test/env_test.dart",
    package_name = "pkg$i",
    tags = ["manual"],
    deps = [
        ":pkg$i",
        "@deps//:flutter",
        "@deps//:flutter_test",
    ],
)
P
    done
    cd "$T/ws_$v"; last 1 bazel build --nobuild //packages/... //packages/pkg0:env_test
  done
}
TWELVE="$(seq -f '//packages/pkg%g:env_test' 12 23 | tr '\n' ' ')"; export TWELVE
first() {
  local v; for v in a b; do
    cd "$T/ws_$v"
    last 3 bazel test //packages/...
    last 4 bazel test --execution_log_json_file="$T/x.json" //packages/pkg23:env_test; python3 "$L/count.py" "$v: one test with a define of its own, after the 24 without" "$T/x.json" | say
    last 4 bazel test --execution_log_json_file="$T/x.json" $TWELVE; python3 "$L/count.py" "$v: then 11 more tests with the same define" "$T/x.json" | say
  done
}
value() { # WORKSPACE: another value of the define in every test that has it
  local n="$RANDOM$RANDOM"; sed -i "s/defines = \[\"API=.*\"\]/defines = [\"API=$n\"]/" "$1"/packages/*/BUILD.bazel
}
export -f value
timing() {
  python3 "$AB" --name one_test_after_a_new_value --pairs 6 --warmup 1 --prep-a "value $T/ws_a" --prep-b "value $T/ws_b" \
    --a "cd $T/ws_a && bazel test //packages/pkg23:env_test" --b "cd $T/ws_b && bazel test //packages/pkg23:env_test"
  python3 "$AB" --name twelve_tests_after_a_new_value --pairs 5 --warmup 0 --prep-a "value $T/ws_a" --prep-b "value $T/ws_b" \
    --a "cd $T/ws_a && bazel test $TWELVE" --b "cd $T/ws_b && bazel test $TWELVE"
}
same() { # the test's kernel with the base it runs on, and a define the framework does read
  local v; for v in a b; do
    cd "$T/ws_$v"; sed -i 's/defines = \["API=.*"\]/defines = ["API=staging"]/' packages/*/BUILD.bazel; last 1 bazel build //packages/pkg23:env_test
    cp -L bazel-bin/packages/pkg23/env_test.dill "$T/env_$v.dill"; cp -L "$(find -L bazel-bin/packages/pkg23/env_test.runfiles -name '*flutter_base.dill' | head -1)" "$T/base_$v.dill"
    sed -i 's/defines = \["API=staging"\]/defines = ["FLUTTER_APP_FLAVOR=dev", "API=staging"]/' packages/pkg22/BUILD.bazel
    last 4 bazel test --execution_log_json_file="$T/x.json" //packages/pkg22:env_test; python3 "$L/count.py" "$v: a test with FLUTTER_APP_FLAVOR" "$T/x.json" | say
  done
  cmp "$T/env_a.dill" "$T/env_b.dill" && cmp "$T/base_a.dill" "$T/base_b.dill" && echo "the test's kernel ($(stat -c %s "$T/env_a.dill") bytes) and its base ($(stat -c %s "$T/base_a.dill") bytes) are identical" | say
}
analysis() {
  local v r; for v in a b; do r="$BASE"; [ $v = b ] && r="$HEAD"; python3 "$L/gen.py" "$T/big_$v" "$r" --packages 200 --files 5; done
  python3 "$AB" --name analysis_200_packages --pairs 12 --warmup 2 --a "cd $T/big_a && bazel build --nobuild --define=n=\$RANDOM\$RANDOM //packages/..." --b "cd $T/big_b && bazel build --nobuild --define=n=\$RANDOM\$RANDOM //packages/..."
  for v in a b; do (cd "$T/big_$v" && echo "heap $v: $(bazel info used-heap-size-after-gc 2> /dev/null)" | say; bazel shutdown); done
}
covering() {
  for v in a b; do (cd "$T/ws_$v" && bazel shutdown); done
  cd "$HEAD/rules_flutter"; last 40 bazel test --output_groups=-dart_analyze,-dart_format //flutter/tests:all //tests/... --test_tag_filters=-manual --build_tests_only --keep_going --test_output=errors
}
smoke check
section first first
section timing timing first
section same same first
section analysis analysis
section covering covering
finish
