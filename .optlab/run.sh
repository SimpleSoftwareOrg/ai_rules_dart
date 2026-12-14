#!/usr/bin/env bash
# A flutter_test with its own defines: on main its whole closure compiles again; here it fixes the shared modules up, as an application's flavour does.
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
    expect(const String.fromEnvironment('API'), 'staging');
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
timing() {
  python3 "$AB" --name one_test_with_a_define --pairs 5 --warmup 0 --prep-a "cd $T/ws_a && bazel clean && bazel test //packages/..." --prep-b "cd $T/ws_b && bazel clean && bazel test //packages/..." \
    --a "cd $T/ws_a && bazel test //packages/pkg23:env_test" --b "cd $T/ws_b && bazel test //packages/pkg23:env_test"
  python3 "$AB" --name twelve_tests_with_a_define --pairs 5 --warmup 0 --prep-a "cd $T/ws_a && bazel clean && bazel test //packages/..." --prep-b "cd $T/ws_b && bazel clean && bazel test //packages/..." \
    --a "cd $T/ws_a && bazel test $TWELVE" --b "cd $T/ws_b && bazel test $TWELVE"
}
smoke check
section first first
section timing timing first
finish
