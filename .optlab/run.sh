#!/usr/bin/env bash
# #852's idea on iOS: five integration test files of e2e/integration_ios (copies of app_test.dart) as five
# `flutter_integration_test` targets (A, as today: five apps, five installs and launches) against one target over
# the same five files (B: a generated all_test.dart that runs each file's main in a group; no rule change).
# After an app edit (lib/main.dart) and run-only (no edit, --nocache_test_results), 5 alternating pairs each; one
# profile and execution log of each side after an edit (kernel, bundle, test run).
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
  bazel test $A $B --profile="$OUT/first.json.gz" > "$OUT/first.log" 2>&1 || { grep -nE 'ERROR|error:|FAILED' "$OUT/first.log" | head -30; tail -100 "$OUT/first.log"; return 1; }
  say "first build and test of A and B: $((SECONDS - t)) s"; grep -E "PASSED|FAILED|Executed|processes" "$OUT/first.log" | tail -12
  python3 "$L/prof.py" "$OUT/first.json.gz" first 15
  ls -la bazel-testlogs/lab_all/ || true
  grep -cE "^\s*<testcase" bazel-testlogs/lab_all/test.xml || true
  grep -cE "^\s*<testcase" bazel-testlogs/lab_1/test.xml || true
  grep -iE "boot|reus|simulator" bazel-testlogs/lab_1/test.log | head -8 || true
  grep -iE "boot|reus|simulator" bazel-testlogs/lab_2/test.log | head -8 || true
}

profiles() { # one build-and-test of each side after an edit, with profile and execution log
  cd "$E"; local s t
  for s in A B; do
    edit; t=$SECONDS
    bazel test ${!s} --profile="$OUT/edit-$s.json.gz" --execution_log_json_file="$OUT/x-edit-$s.json" > "$OUT/edit-$s.log" 2>&1 || { tail -100 "$OUT/edit-$s.log"; return 1; }
    say "edit + test $s: $((SECONDS - t)) s; $(grep -E 'processes' "$OUT/edit-$s.log" | tail -1)"
    python3 "$L/prof.py" "$OUT/edit-$s.json.gz" "edit-$s" 25
    python3 "$L/execlog.py" "$OUT/x-edit-$s.json" | head -25
  done
  for s in lab_1 lab_2 lab_5 lab_all; do echo "== $s"; grep -E "install|launch|boot|took|elapsed|Duration|seconds" bazel-testlogs/$s/test.log | head -12 || true; grep -E "testsuite |testcase " bazel-testlogs/$s/test.xml | head -3 || true; done
}

ab_edit() { cd "$GITHUB_WORKSPACE"; python3 "$L/ab.py" --name ios_integ5_edit --pairs 5 --warmup 0 --prep-a edit --prep-b edit --a "cd $E && bazel test $A" --b "cd $E && bazel test $B"; }
ab_run() { cd "$GITHUB_WORKSPACE"; python3 "$L/ab.py" --name ios_integ5_run --pairs 5 --warmup 0 --a "cd $E && bazel test --nocache_test_results $A" --b "cd $E && bazel test --nocache_test_results $B"; }

smoke setup
section first first
section profiles profiles first
section ab_edit ab_edit first
section ab_run ab_run first
finish
