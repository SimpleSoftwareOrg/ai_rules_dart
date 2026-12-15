#!/usr/bin/env bash
# Does `bazel test` wait for the dart_analyze aspect (e2e .bazelrc: test --aspects=...dart_analyze, --output_groups=
# +dart_analyze,+dart_format) before it starts an iOS integration test? Run 49500301014 (#852 comment): after an app edit
# the one-program target lab_all was signed at 13.4 s but its test started at 34.5 s, when DartAnalyze (31.6 s) ended.
# A: edit + `bazel test //:lab_all` as the workspace configures it. B: the same with the two analysis output groups
# taken out (no analysis, no format check). Timelines of one profiled edit each; 5 alternating pairs.
set -uo pipefail
export SMOKE_LIMIT=300 SECTION_LIMIT=1500
. "$HEAD/.optlab/sections.sh"
export OUT="$GITHUB_WORKSPACE/optlab-out" L="$HEAD/.optlab" E="$HEAD/rules_flutter/e2e/integration_ios"
say() { echo "$*" | tee -a "$GITHUB_STEP_SUMMARY"; }
say "$(sw_vers -productVersion), $(sysctl -n hw.ncpu) CPUs, $(xcodebuild -version | tr '\n' ' ')"
cat >> ~/.bazelrc <<R
common --repository_cache=$RUNNER_TEMP/rc
common --repo_env=APPLE_SUPPORT_LAYERING_CHECK_BETA=0
common --color=no --curses=no
test --test_output=errors
R
A="//:lab_1 //:lab_2 //:lab_3 //:lab_4 //:lab_5"
export A
B="//:lab_all"
export B

setup() {
  cd "$E"; grep -q "^flutter_integration_test($" BUILD.bazel; grep -q "title: 'Integration iOS Counter'" lib/main.dart
  local i
  # A copy runs under its own target's bundle id: the one check of app_test.dart that names app_test's id asks the plugin instead
  python3 - <<'P2'
t = open("integration_test/app_test.dart").read()
a = "    const expectedBundleId = 'com.example.app.app-test.h1715444662';\n"
assert t.count(a) == 1
t = t.replace(a, "    final id = await const IosGreetingPlugin().getAppBundleId();\n    final expectedBundleId = id!;\n")
for i in range(1, 6): open("integration_test/lab_%d_test.dart" % i, "w").write(t)
P2
  {
    printf "import 'package:flutter_test/flutter_test.dart';\nimport 'package:integration_test/integration_test.dart';\n\n"
    for i in 1 2 3 4 5; do printf "import 'lab_%d_test.dart' as lab_%d;\n" "$i" "$i"; done
    printf "\nvoid main() {\n  IntegrationTestWidgetsFlutterBinding.ensureInitialized();\n"
    for i in 1 2 3 4 5; do printf "  group('lab_%d', lab_%d.main);\n" "$i" "$i"; done
    printf "}\n"
  } > integration_test/all_test.dart
  cat integration_test/all_test.dart
  python3 - BUILD.bazel <<'P'
import sys
p = sys.argv[1]; t = open(p).read()
s = t.index("flutter_integration_test(\n    name = \"app_test\",")
e = t.index("\n)\n", s) + 3
blk = t[s:e]
assert 'srcs = ["integration_test/app_test.dart"],' in blk
add = "\n# Lab: five test files of one app, each its own target (A) and all five as one program (B).\n"
for i in range(1, 6):
    add += "\n" + blk.replace('name = "app_test"', 'name = "lab_%d"' % i).replace("integration_test/app_test.dart", "integration_test/lab_%d_test.dart" % i)
allb = blk.replace('name = "app_test"', 'name = "lab_all"').replace(
    'srcs = ["integration_test/app_test.dart"],',
    'srcs = ["integration_test/all_test.dart"] + ["integration_test/lab_%d_test.dart" % i for i in range(1, 6)],\n    main = "integration_test/all_test.dart",')
open(p, "w").write(t + add + "\n" + allb)
P
  tail -30 BUILD.bazel
}
edit() { python3 - "$E/lib/main.dart" <<'P'
import random, re, sys
p = sys.argv[1]; t = open(p).read(); n = random.randrange(10**9)
t2 = re.sub(r"title: 'Integration iOS Counter[^']*'", "title: 'Integration iOS Counter %d'" % n, t, count=1); assert t2 != t; open(p, "w").write(t2)
P
}
export -f edit

first() {
  cd "$E"; local t=$SECONDS
  bazel test $B > "$OUT/first.log" 2>&1 || { grep -nE 'ERROR|error:|FAILED' "$OUT/first.log" | head -30; tail -100 "$OUT/first.log"; return 1; }
  say "first build and test of B: $((SECONDS - t)) s"; grep -E "PASSED|FAILED|Executed|processes" "$OUT/first.log" | tail -4
  grep -cE "^\s*<testcase" bazel-testlogs/lab_all/test.xml || true
}
NOAN="--output_groups=-dart_analyze,-dart_format"
export NOAN
timeline() {
  cd "$E"; local s t f
  for s in A B; do
    f=""; [ "$s" = B ] && f="$NOAN"
    edit; t=$SECONDS
    bazel test $f $B --profile="$OUT/tl-$s.json.gz" > "$OUT/tl-$s.log" 2>&1 || { tail -60 "$OUT/tl-$s.log"; return 1; }
    say "edit + test, $s: $((SECONDS - t)) s; $(grep -E 'processes' "$OUT/tl-$s.log" | tail -1)"
    python3 "$L/tl.py" "$OUT/tl-$s.json.gz" "$s"
    python3 "$L/prof.py" "$OUT/tl-$s.json.gz" "tl-$s" 6 | sed -n 1,3p
  done
  # the same B twice more: is the aspect's work really gone (a check that it does not run hidden)?
  edit; bazel test $NOAN $B --execution_log_json_file="$OUT/x-B.json" > "$OUT/x-B.log" 2>&1 || true
  python3 "$L/execlog.py" "$OUT/x-B.json" | head -16
}
ab_gate() { cd "$GITHUB_WORKSPACE"; python3 "$L/ab.py" --name ios_integ_analysis_gate --pairs 5 --warmup 0 --prep-a edit --prep-b edit --a "cd $E && bazel test $B" --b "cd $E && bazel test $NOAN $B"; }
ab_run() { cd "$GITHUB_WORKSPACE"; python3 "$L/ab.py" --name ios_integ5_run --pairs 3 --warmup 0 --a "cd $E && bazel test --nocache_test_results $A" --b "cd $E && bazel test --nocache_test_results $B"; }

smoke setup
section first first
section timeline timeline first
section ab_gate ab_gate first
finish
