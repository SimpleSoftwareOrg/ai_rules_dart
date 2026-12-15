#!/usr/bin/env bash
# flutter_test from an app-jit snapshot of the framework (core snapshot of platform + base dill, then app-jit compiled
# with --compile_all), in a real `bazel test` flow. A: main. B: the runner passes the snapshot and drops the base dill.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY"; export N="$T/snap"
. "$L/sections.sh"
say() { tee -a "$S"; }
HEAVY='import '"'"'package:flutter/material.dart'"'"';
import '"'"'package:flutter_test/flutter_test.dart'"'"';

void main() {
  for (var i = 0; i < 40; i++) {
    testWidgets('"'"'scrolls a long list $i'"'"', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ListView.builder(
            itemCount: 1000,
            itemBuilder: (context, n) => ListTile(leading: const Icon(Icons.add), title: Text('"'"'row $n of $i'"'"'), subtitle: Text('"'"'x'"'"' * (n % 40 + 1))),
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
'
check() {
  python3 "$AB" --name smoke_ab --pairs 2 --warmup 0 --a true --b true > /dev/null
  local v r; for v in a b; do
    r="$BASE"; [ $v = b ] && r="$HEAD"; python3 "$L/gen.py" "$T/ws_$v" "$r" --packages 24 --files 5
    printf '%s' "$HEAVY" > "$T/ws_$v/packages/pkg0/test/heavy_test.dart"
    sed -n '/^flutter_test(/,/^)/p' "$T/ws_$v/packages/pkg0/BUILD.bazel" | sed 's/name = "a_test"/name = "heavy_test"/; s#test/a_test.dart#test/heavy_test.dart#' > "$T/h"
    grep -q heavy_test.dart "$T/h"; printf '\n' >> "$T/ws_$v/packages/pkg0/BUILD.bazel"; cat "$T/h" >> "$T/ws_$v/packages/pkg0/BUILD.bazel"
  done
  echo "build --test_env=OPTLAB_SNAPSHOT_DIR=$N" >> "$T/ws_b/.bazelrc"
  cat "$T/ws_b/packages/pkg0/BUILD.bazel" | tail -15
  for v in a b; do cd "$T/ws_$v"; last 1 bazel build --nobuild //packages/...; done
}
snapshot() { # in B: build, then make the two snapshots from what the tests run on
  cd "$T/ws_b"; last 2 bazel build //packages/...
  local E base pl gs; E="$(bazel info output_base 2> /dev/null)/external"
  base="$(find -L bazel-bin/external -name 'flutter_test.flutter_base.dill' | head -1)"; pl="$(find -L "$E"/ai_rules_flutter++flutter+flutter_linux-x64 -path '*patched-sdk/flutter_patched_sdk/platform_strong.dill' | head -1)"
  gs="$E/ai_rules_flutter++flutter+flutter_linux-x64/host-tools/gen_snapshot"; ls -lL "$base" "$pl" "$gs"
  mkdir -p "$N/j"; cat "$pl" "$base" > "$N/all.dill"
  /usr/bin/time -f 'core snapshot: %e s, %M kB' "$gs" --snapshot_kind=core --enable_mirrors=false --enable_asserts --snapshot_data="$N/data.bin" --snapshot_text="$N/text.bin" "$N/all.dill" 2>&1 | tail -3 | say
  /usr/bin/time -f 'app-jit snapshot: %e s, %M kB' "$gs" --snapshot_kind=app-jit --enable_mirrors=false --enable_asserts --compile_all \
    --load_vm_snapshot_data="$N/data.bin" --load_vm_snapshot_instructions="$N/text.bin" --load_isolate_snapshot_data="$N/data.bin" --load_isolate_snapshot_instructions="$N/text.bin" \
    --snapshot_data="$N/j/data.bin" --snapshot_text="$N/j/text.bin" "$N/all.dill" 2>&1 | tail -3 | say
  rm "$N/all.dill"; du -b "$N"/*.bin "$N"/j/*.bin | say
}
first() {
  local v; for v in a b; do cd "$T/ws_$v"; last 3 bazel test //packages/... --test_output=errors; echo "$v: $(grep -c . <(find -L bazel-testlogs/packages -name test.xml)) test.xml"; done
  grep -ho 'tests="[0-9]*" failures="[0-9]*"' "$T"/ws_a/bazel-testlogs/packages/*/*/test.xml | sort | uniq -c | sed 's/^/a /'
  grep -ho 'tests="[0-9]*" failures="[0-9]*"' "$T"/ws_b/bazel-testlogs/packages/*/*/test.xml | sort | uniq -c | sed 's/^/b /'
}
edit() { local n="$RANDOM$RANDOM"; sed -i "s#^// edit .*##" "$1/packages/pkg23/test/a_test.dart"; echo "// edit $n" >> "$1/packages/pkg23/test/a_test.dart"; }
export -f edit
timing() {
  python3 "$AB" --name all_25_tests_again --pairs 6 --warmup 1 --a "cd $T/ws_a && bazel test --nocache_test_results //packages/..." --b "cd $T/ws_b && bazel test --nocache_test_results //packages/..."
  python3 "$AB" --name one_test_after_an_edit_of_it --pairs 12 --warmup 1 --prep-a "edit $T/ws_a" --prep-b "edit $T/ws_b" \
    --a "cd $T/ws_a && bazel test //packages/pkg23:a_test" --b "cd $T/ws_b && bazel test //packages/pkg23:a_test"
  python3 "$AB" --name a_long_test_40_cases --pairs 5 --warmup 1 --a "cd $T/ws_a && bazel test --nocache_test_results //packages/pkg0:heavy_test" --b "cd $T/ws_b && bazel test --nocache_test_results //packages/pkg0:heavy_test"
  local v; for v in a b; do cd "$T/ws_$v"; bazel test --nocache_test_results //packages/pkg0:heavy_test > /dev/null 2>&1; echo "$v heavy_test: $(grep -o 'tests="[0-9]*" failures="[0-9]*"' bazel-testlogs/packages/pkg0/heavy_test/test.xml | head -1)" | say; done
}
coverage() {
  local v; for v in a b; do cd "$T/ws_$v"; last 3 bazel coverage --combined_report=lcov //packages/pkg23:a_test //packages/pkg0:heavy_test; cp -L bazel-out/_coverage/_coverage_report.dat "$T/cov_$v.dat"; done
  echo "coverage: $(grep -c ^DA "$T/cov_a.dat") lines in A, $(grep -c ^DA "$T/cov_b.dat") in B" | say
  wc -l "$T"/cov_*.dat; if cmp "$T/cov_a.dat" "$T/cov_b.dat"; then echo "LCOV of two tests identical ($(wc -c < "$T/cov_a.dat") bytes)" | say; else diff "$T/cov_a.dat" "$T/cov_b.dat" | head -40; return 1; fi
}
memory() { # the tester's peak RSS, four tests at once
  local v; for v in a b; do cd "$T/ws_$v"; /usr/bin/time -f "$v: bazel test of 24 tests %e s, (client)" bazel test --nocache_test_results //packages/... --run_under='/usr/bin/time -f TESTER_RSS=%M' > /dev/null 2>&1 || true
    echo "$v: peak RSS per test (kB), median $(grep -h -o 'TESTER_RSS=[0-9]*' bazel-testlogs/packages/*/a_test/test.log | cut -d= -f2 | sort -n | awk '{a[NR]=$1} END {print a[int((NR+1)/2)] ", max " a[NR] ", n " NR}')" | say; done
}
covering() {
  for v in a b; do (cd "$T/ws_$v" && bazel shutdown); done
  cd "$HEAD/rules_flutter"; last 40 bazel test --output_groups=-dart_analyze,-dart_format //flutter/tests:all //tests/... --test_tag_filters=-manual --build_tests_only --keep_going --test_output=errors
}
smoke check
section snapshot snapshot
section first first snapshot
section timing timing first
section coverage coverage first
section memory memory first
section covering covering
finish
