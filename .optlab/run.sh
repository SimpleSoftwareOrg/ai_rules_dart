#!/usr/bin/env bash
# L7 integ-linux: the life of a Linux desktop integration test, Bazel (`flutter_integration_test`, e2e/integration_linux,
# main) against stock `flutter test integration_test -d linux` (Flutter 3.47.7, the rules' default line) for the same app
# and test; then 10 tests (10 copies of app_test.dart, each its own target / file): what each test builds and runs again.
# Bazel: clean test by phase (profile, exec log), run-only, after an app edit, after a test edit; then 10 targets: added
# cost, after an app edit (exec logs: which spawns re-ran with the same output), run-only with 4 and 1 test jobs.
# Stock: a copy of the workspace with the plugin as a pub path plugin (pubspec + CMakeLists) and a `flutter create` runner.
set -uo pipefail
. "$HEAD/.optlab/sections.sh"
L="$HEAD/.optlab/lib"; O="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$O"
printf 'common --noshow_progress\ncommon --color=no\ncommon --repository_cache=%s\n' "$RUNNER_TEMP/repo-cache" >> ~/.bazelrc
sudo fallocate -l 6G /extra.swap && sudo chmod 600 /extra.swap && sudo mkswap /extra.swap > /dev/null && sudo swapon /extra.swap
SECTION_LIMIT=1300
W="$HEAD/rules_flutter/e2e/integration_linux"; S="$RUNNER_TEMP/stock/integration_linux"; F="$RUNNER_TEMP/flutter"
export PATH="$F/bin:$PATH"
N=10
BZ_FLAGS="-c dbg"  # round 2: debug, as `flutter test integration_test` (round 1 measured the default, release AOT)
T10=$(for i in $(seq 0 $((N - 1))); do printf '//:lab_%d ' "$i"; done)
now() { date +%s.%N; }
dt() { python3 -c "print(f'{$(now) - $1:.2f}')"; }

check() {
  grep -q "You have pushed the button this many times:" "$W/lib/main.dart"
  grep -q "^flutter_integration_test($" "$W/BUILD.bazel"
  cd "$W"
  for i in $(seq 0 $((N - 1))); do cp integration_test/app_test.dart "integration_test/lab_${i}_test.dart"; done
  cat >> BUILD.bazel <<'B'

# Lab: ten tests of the same app, each its own target (copies of app_test.dart).
[flutter_integration_test(
    name = "lab_%d" % i,
    package_name = "integration_linux",
    size = "large",
    srcs = ["integration_test/lab_%d_test.dart" % i],
    app_srcs = ["lib/main.dart"],
    platform = "linux",
    pub_packages = "@deps//packages",
    pubspec = "pubspec.yaml",
    pubspec_srcs = ["assets/logo.png"],
    deps = [
        "//linux_greeting_plugin",
        "@deps//:flutter",
        "@deps//:flutter_test",
        "@deps//:integration_test",
    ],
) for i in range(10)]
B
}

stock_setup() {
  local t=$SECONDS
  sudo apt-get update -qq > /dev/null 2>&1 || true
  last 3 sudo apt-get install -y -qq xvfb clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev
  echo "apt: $((SECONDS - t)) s"; t=$SECONDS
  git clone -q --depth 1 -b 3.47.7 https://github.com/flutter/flutter.git "$F"
  flutter config --no-analytics > /dev/null 2>&1 || true; flutter --disable-analytics > /dev/null 2>&1 || true
  last 2 flutter --version; last 2 flutter precache --linux; echo "Flutter: $((SECONDS - t)) s"
  mkdir -p "$(dirname "$S")"; cp -r "$W" "$S"; cd "$S"; rm -f bazel-* BUILD.bazel MODULE.bazel MODULE.bazel.lock linux_greeting_plugin/BUILD.bazel
  mkdir -p /tmp/aside; mv integration_test/app_test.dart /tmp/aside/
  cat > linux_greeting_plugin/pubspec.yaml <<'Y'
name: linux_greeting_plugin
version: 0.0.1
publish_to: none
environment:
  sdk: ^3.13.0
  flutter: ">=3.0.0"
dependencies:
  flutter:
    sdk: flutter
flutter:
  plugin:
    platforms:
      linux:
        pluginClass: LinuxGreetingPlugin
Y
  cat > linux_greeting_plugin/linux/CMakeLists.txt <<'C'
cmake_minimum_required(VERSION 3.10)
set(PROJECT_NAME "linux_greeting_plugin")
project(${PROJECT_NAME} LANGUAGES CXX)
set(PLUGIN_NAME "${PROJECT_NAME}_plugin")
add_library(${PLUGIN_NAME} SHARED "linux_greeting_plugin.cc")
apply_standard_settings(${PLUGIN_NAME})
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter)
target_link_libraries(${PLUGIN_NAME} PRIVATE PkgConfig::GTK)
set(linux_greeting_plugin_bundled_libraries "" PARENT_SCOPE)
C
  python3 - pubspec.yaml <<'P'
import sys; p = sys.argv[1]; s = open(p).read()
s = s.replace("dependencies:\n  flutter:\n    sdk: flutter\n", "dependencies:\n  flutter:\n    sdk: flutter\n  linux_greeting_plugin:\n    path: linux_greeting_plugin\n", 1)
open(p, "w").write(s)
P
  last 3 flutter create --platforms=linux --project-name integration_linux .
  last 3 flutter pub get
  ls integration_test linux
}

bz() { # bz TAG ARGS...: bazel test with a profile and an exec log; prints wall and Bazel's process line
  local tag=$1 t; shift; t=$(now)
  bazel test $BZ_FLAGS --test_output=errors --profile="$O/p-$tag.json.gz" --execution_log_json_file="$O/x-$tag.json" "$@" > "/tmp/bz-$tag.log" 2>&1 || { tail -100 "/tmp/bz-$tag.log"; return 1; }
  echo "$tag: $(dt "$t") s wall; $(grep -E 'processes' "/tmp/bz-$tag.log" | tail -1); $(grep -E 'Executed' "/tmp/bz-$tag.log" | tail -1)"
}
tedit() { sed -i "s|and calls Linux C++ plugin[^']*'|and calls Linux C++ plugin$2'|" "$1"; }

bazel1() {
  cd "$W"
  bz clean1 //:lab_0
  python3 "$L/prof.py" "$O/p-clean1.json.gz" --top 25; python3 "$L/execlog.py" "$O/x-clean1.json"
  local i
  for i in 1 2 3; do bz run1-$i //:lab_0 --nocache_test_results; done
  python3 - "$O" <<'P'
import gzip, json, sys
for i in (1, 2, 3):
    ev = json.load(gzip.open(f"{sys.argv[1]}/p-run1-{i}.json.gz"))["traceEvents"]
    t = [e for e in ev if e.get("ph") == "X" and (e.get("args") or {}).get("mnemonic") == "TestRunner"]
    print("run-only: TestRunner", [round(e["dur"] / 1e6, 2) for e in t])
P
  for i in 1 2 3; do
    sed -i "s|You have pushed the button[^']*:|You have pushed the button (a$i) times:|" lib/main.dart
    bz app1-$i //:lab_0
  done
  python3 "$L/prof.py" "$O/p-app1-3.json.gz" --top 20
  for i in 1 2 3; do
    tedit integration_test/lab_0_test.dart " (e$i)"
    bz test1-$i //:lab_0
  done
  python3 "$L/prof.py" "$O/p-test1-3.json.gz" --top 20
  tedit integration_test/lab_0_test.dart ""
  python3 "$L/editlog.py" clean="$O/x-clean1.json" app-edit-1="$O/x-app1-1.json" app-edit-2="$O/x-app1-2.json" test-edit-1="$O/x-test1-1.json" | head -80
}

suite_gen() {
  # Prototype: all ten test files in one program (one kernel per edit instead of ten), one app run for all of them.
  cd "$W"
  {
    printf "import 'package:flutter_test/flutter_test.dart';\nimport 'package:integration_test/integration_test.dart';\n\n"
    for i in $(seq 0 $((N - 1))); do printf "import 'lab_%d_test.dart' as lab_%d;\n" "$i" "$i"; done
    printf "\nvoid main() {\n  IntegrationTestWidgetsFlutterBinding.ensureInitialized();\n"
    for i in $(seq 0 $((N - 1))); do printf "  group('lab_%d', lab_%d.main);\n" "$i" "$i"; done
    printf "}\n"
  } > integration_test/all_test.dart
  cat integration_test/all_test.dart
  cat >> BUILD.bazel <<'B'

# Lab: the same ten test files as one program.
flutter_integration_test(
    name = "lab_all",
    package_name = "integration_linux",
    size = "large",
    srcs = ["integration_test/all_test.dart"] + ["integration_test/lab_%d_test.dart" % i for i in range(10)],
    main = "integration_test/all_test.dart",
    app_srcs = ["lib/main.dart"],
    platform = "linux",
    pub_packages = "@deps//packages",
    pubspec = "pubspec.yaml",
    pubspec_srcs = ["assets/logo.png"],
    deps = [
        "//linux_greeting_plugin",
        "@deps//:flutter",
        "@deps//:flutter_test",
        "@deps//:integration_test",
    ],
)
B
}
pairs() { # pairs MODE: A = ten targets, B = the same ten files as one program; an app edit before every build
  cd "$W"; local mode=$1 i flags
  if [ "$mode" = release ]; then flags="-c fastbuild"; else flags="-c dbg"; fi
  bz $mode-first-sep $T10 $flags; bz $mode-first-all //:lab_all $flags
  for i in 1 2 3 4 5; do
    sed -i "s|You have pushed the button[^']*:|You have pushed the button ($mode a$i) times:|" lib/main.dart
    bz $mode-A-$i $T10 $flags
    sed -i "s|You have pushed the button[^']*:|You have pushed the button ($mode b$i) times:|" lib/main.dart
    bz $mode-B-$i //:lab_all $flags
  done
  python3 - "$O" "$mode" <<'Q'
import gzip, json, statistics as st, sys, math
O, mode = sys.argv[1:]
def wall(tag):
    ev = json.load(gzip.open(f"{O}/p-{tag}.json.gz"))["traceEvents"]
    xs = [e for e in ev if e.get("ph") == "X"]
    return (max(e["ts"] + e["dur"] for e in xs) - min(e["ts"] for e in xs)) / 1e6
def mn(tag, m):
    ev = json.load(gzip.open(f"{O}/p-{tag}.json.gz"))["traceEvents"]
    return sum(e["dur"] for e in ev if e.get("ph") == "X" and (e.get("args") or {}).get("mnemonic") == m) / 1e6
A = [wall(f"{mode}-A-{i}") for i in range(1, 6)]; B = [wall(f"{mode}-B-{i}") for i in range(1, 6)]
d = [b - a for a, b in zip(A, B)]; k = sum(1 for x in d if x < 0); n = len(d)
p = sum(math.comb(n, j) for j in range(0, min(k, n - k) + 1)) * 2 / 2 ** n
print(f"### {mode}: app edit, then `bazel test`; A = 10 targets (one test file each), B = one target, the 10 files as one program (5 pairs, A B alternating)")
print(f"| | A median (min..max) | B median (min..max) | B-A median of pairs | B faster | sign test p |\n|---|---|---|---|---|---|")
print(f"| profile span | {st.median(A):.2f} ({min(A):.2f}..{max(A):.2f}) | {st.median(B):.2f} ({min(B):.2f}..{max(B):.2f}) | {st.median(d):+.2f} s | {k}/{n} | {min(p, 1):.3f} |")
for m in ("FlutterKernelCompile", "FlutterAotElf", "TestRunner", "FlutterLinuxBundle", "DartAnalyze"):
    a = st.median(mn(f"{mode}-A-{i}", m) for i in range(1, 6)); b = st.median(mn(f"{mode}-B-{i}", m) for i in range(1, 6))
    print(f"| {m} summed | {a:.2f} | {b:.2f} | | | |")
Q
}
bazel10() {
  cd "$W"
  bz add9 $T10
  python3 "$L/prof.py" "$O/p-add9.json.gz" --top 25; python3 "$L/execlog.py" "$O/x-add9.json"
  local i
  for i in 1 2; do
    sed -i "s|You have pushed the button[^']*:|You have pushed the button (b$i) times:|" lib/main.dart
    bz app10-$i $T10
  done
  python3 "$L/prof.py" "$O/p-app10-2.json.gz" --top 25
  python3 "$L/editlog.py" add9="$O/x-add9.json" app10-1="$O/x-app10-1.json" app10-2="$O/x-app10-2.json" | head -90
  bz run10-j4 $T10 --nocache_test_results
  bz run10-j1 $T10 --nocache_test_results --local_test_jobs=1
  python3 - "$O" <<'P'
import gzip, json, sys
for tag in ("run10-j4", "run10-j1"):
    ev = json.load(gzip.open(f"{sys.argv[1]}/p-{tag}.json.gz"))["traceEvents"]
    t = sorted(round(e["dur"] / 1e6, 2) for e in ev if e.get("ph") == "X" and (e.get("args") or {}).get("mnemonic") == "TestRunner")
    print(tag, "TestRunner durations", t, "sum", round(sum(t), 1))
P
  cp "$(bazel info bazel-testlogs 2> /dev/null)/lab_0/test.log" "$O/lab_0-test.log" 2> /dev/null || true
  bazel shutdown
}

stock() {
  cd "$S"; local t i
  (Xvfb :99 -screen 0 1280x1024x24 > /dev/null 2>&1 &); sleep 2; export DISPLAY=:99
  t=$(now); last 4 flutter test integration_test/lab_0_test.dart -d linux; echo "stock 1 test, first: $(dt "$t") s"
  for i in 1 2 3; do t=$(now); last 2 flutter test integration_test/lab_0_test.dart -d linux; echo "stock 1 test, again $i: $(dt "$t") s"; done
  for i in 1 2 3; do
    sed -i "s|You have pushed the button[^']*:|You have pushed the button (s$i) times:|" lib/main.dart
    t=$(now); last 2 flutter test integration_test/lab_0_test.dart -d linux; echo "stock 1 test after an app edit $i: $(dt "$t") s"
  done
  for i in 1 2; do
    tedit integration_test/lab_0_test.dart " (s$i)"
    t=$(now); last 2 flutter test integration_test/lab_0_test.dart -d linux; echo "stock 1 test after a test edit $i: $(dt "$t") s"
  done
  tedit integration_test/lab_0_test.dart ""
  local rc=0
  t=$(now); flutter test integration_test -d linux -r expanded > /tmp/s10.log 2>&1 || rc=$?; echo "stock $N tests (rc $rc): $(dt "$t") s"; tail -40 /tmp/s10.log; cp /tmp/s10.log "$O/s10.log"
  if [ "$rc" != 0 ]; then
    # one file at a time instead: what each test file costs the stock tool when run alone
    t=$(now); for i in $(seq 0 $((N - 1))); do flutter test "integration_test/lab_${i}_test.dart" -d linux > "/tmp/s1-$i.log" 2>&1 || { echo "lab_$i failed"; tail -20 "/tmp/s1-$i.log"; }; done; echo "stock $N test files one by one: $(dt "$t") s"
  fi
  grep -E "Building Linux|Built build|^[0-9]+:[0-9]+ \+" /tmp/s10.log | head -40
  sed -i "s|You have pushed the button[^']*:|You have pushed the button (s10) times:|" lib/main.dart
  rc=0; t=$(now); flutter test integration_test -d linux > /tmp/s10b.log 2>&1 || rc=$?; echo "stock $N tests after an app edit (rc $rc): $(dt "$t") s"; tail -3 /tmp/s10b.log
}

smoke check
# round 3: the A/B of ten targets against one program, in release (the default `bazel test`) and debug
suite_gen
pairs_release() { pairs release; }
pairs_debug() { pairs debug; }
section release pairs_release
section debug pairs_debug
finish
