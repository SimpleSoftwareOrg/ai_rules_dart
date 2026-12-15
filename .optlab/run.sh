#!/usr/bin/env bash
# flutter_tester with --enable-serial-gc: B is this branch, A is main.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY"
. "$L/sections.sh"
say() { tee -a "$S"; }
check() {
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  local v r; for v in a b; do
    r="$BASE"; [ $v = b ] && r="$HEAD"; python3 "$L/gen.py" "$T/ws_$v" "$r" --packages 24 --files 5
    cat > "$T/ws_$v/packages/pkg0/test/heavy_test.dart" <<'P'
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (var i = 0; i < 60; i++) {
    testWidgets('scrolls a long list $i', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ListView.builder(
            itemCount: 1000,
            itemBuilder: (context, n) => ListTile(leading: const Icon(Icons.add), title: Text('row $n of $i'), subtitle: Text('x' * (n % 40 + 1))),
          ),
        ),
      ));
      for (var k = 0; k < 10; k++) {
        await tester.drag(find.byType(ListView), const Offset(0, -400));
        await tester.pump();
      }
      expect(find.byType(ListTile), findsWidgets);
    });
  }
}
P
    cat >> "$T/ws_$v/packages/pkg0/BUILD.bazel" <<'P'

flutter_test(
    name = "heavy_test",
    main = "test/heavy_test.dart",
    package_name = "pkg0",
    tags = ["manual"],
    deps = [
        ":pkg0",
        "@deps//:flutter",
        "@deps//:flutter_test",
    ],
)
P
    cd "$T/ws_$v"; last 1 bazel build --nobuild //packages/... //packages/pkg0:heavy_test
  done
}
prepare() {
  local v t; for v in a b; do
    cd "$T/ws_$v"; last 2 bazel test //packages/... --test_output=errors
    for t in pkg23:a_test pkg0:heavy_test; do
      mkdir -p "$T/d_$v/${t#*:}"; cp "$L/dump.sh" "$T/d_$v/${t#*:}/"; chmod +x "$T/d_$v/${t#*:}/dump.sh"
      last 2 bazel test "//packages/$t" --nocache_test_results --spawn_strategy=local --run_under="$T/d_$v/${t#*:}/dump.sh"
    done
  done
}
one() { # TEST PAIRS
  python3 "$AB" --name "alone_$1" --pairs "$2" --warmup 1 --a "env -i PATH=$PATH bash $T/d_a/$1/replay.sh" --b "env -i PATH=$PATH bash $T/d_b/$1/replay.sh"
  local v i; for i in 1 2 3; do for v in a b; do /usr/bin/time -f "$1 $v: %e s, user %U, sys %S, %M kB" env -i PATH="$PATH" bash "$T/d_$v/$1/replay.sh" 2>&1 | tail -1 | say; done; done
}
small() { one a_test 20; }
heavy() { one heavy_test 6; }
warm() {
  python3 "$AB" --name warm_run_of_24_tests --pairs 12 --warmup 1 \
    --a "cd $T/ws_a && bazel test --nocache_test_results //packages/..." --b "cd $T/ws_b && bazel test --nocache_test_results //packages/..."
}
heavy4() { # four long tests at once: each is its own run of the same target
  python3 "$AB" --name four_long_tests_at_once --pairs 6 --warmup 0 \
    --a "cd $T/ws_a && bazel test --nocache_test_results --runs_per_test=4 //packages/pkg0:heavy_test" --b "cd $T/ws_b && bazel test --nocache_test_results --runs_per_test=4 //packages/pkg0:heavy_test"
}
smoke check
section prepare prepare
section small small prepare
section warm warm prepare
section heavy heavy prepare
section heavy4 heavy4 prepare
finish
