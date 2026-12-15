#!/usr/bin/env bash
# The first minutes of a new user, from the READMEs' quick starts with the released archives: a Dart app with a package:test
# test, and `flutter create`'s counter app with its widget test and a desktop app. Every phase with a profile. Linux and Windows.
set -euo pipefail
if [ "${RUNNER_OS:-}" = Windows ]; then
  export GITHUB_WORKSPACE="${GITHUB_WORKSPACE//\\//}" RUNNER_TEMP="${RUNNER_TEMP//\\//}" MSYS2_ARG_CONV_EXCL="*" MSYS_NO_PATHCONV=1
  export BASE="${BASE//\\//}" HEAD="${HEAD//\\//}" AB="${AB//\\//}"
  for f in "$HOME/.bazelrc" "$(cygpath -u "$USERPROFILE")/.bazelrc"; do [ -f "$f" ] || touch "$f"; echo "== $f"; cat "$f"; done
  sed -i '/output_base/d' "$(cygpath -u "$USERPROFILE")/.bazelrc"
  python3() { python "$@"; }
fi
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
MODE=$(cat "$HEAD/.optlab/mode") # linux | windows-dart | windows-flutter
P="$HEAD/.optlab/prof.py"; DV=0.45.0; FV=0.51.0; REL=https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download
if [ "$RUNNER_OS" = Windows ]; then W=C:/q; else W="$SCR/q"; fi # short paths on Windows
mkdir -p "$W"; RCQ="$W/rc"
nat() { if [ "$RUNNER_OS" = Windows ]; then cygpath -m "$1"; else echo "$1"; fi; }

integrity() { # URL: the archive's integrity, as its release notes carry it
  curl -fsSL -o "$W/a.tgz" "$1"; echo "sha256-$(openssl dgst -sha256 -binary "$W/a.tgz" | base64 | tr -d '\n')"; }
qd() { # DIR: the Dart quick start: rules_dart's README, a library, a binary, a test with package:test
  local d="$1"; mkdir -p "$d/lib" "$d/bin" "$d/test"
  cat >"$d/MODULE.bazel" <<EOM
module(name = "quick_dart")
bazel_dep(name = "ai_rules_dart", version = "$DV", repo_name = "rules_dart")
archive_override(
    module_name = "ai_rules_dart",
    urls = ["$REL/rules_dart-v$DV/rules_dart-v$DV.tar.gz"],
    integrity = "$IDART",
    strip_prefix = "rules_dart-$DV",
)
dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")
dart.toolchain(dart_version = "3.14.2")
use_repo(dart, "dart_toolchains")
register_toolchains("@dart_toolchains//:all")
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "pub_deps", lock = "//:pubspec.lock")
use_repo(pub, "pub_deps")
EOM
  cp "$BASE/rules_dart/e2e/dart_test_pkg/pubspec.lock" "$d/pubspec.lock"
  printf 'name: greeter\nenvironment:\n  sdk: ^3.11.0\ndev_dependencies:\n  test: any\n' >"$d/pubspec.yaml"
  cat >"$d/BUILD.bazel" <<'EOB'
load("@rules_dart//dart:defs.bzl", "dart_binary", "dart_library", "dart_test")
exports_files(["pubspec.lock"])
dart_library(name = "greeter", package_name = "greeter", srcs = glob(["lib/**/*.dart"]))
dart_binary(name = "app", main = "bin/main.dart", deps = [":greeter"])
dart_test(name = "greeter_test", size = "small", main = "test/greeter_test.dart", deps = [":greeter", "@pub_deps//:test"])
EOB
  echo "String greet(String name) => 'Hello, \$name!';" >"$d/lib/greeter.dart"
  printf "import 'package:greeter/greeter.dart';\nvoid main() => print(greet('world'));\n" >"$d/bin/main.dart"
  printf "import 'package:greeter/greeter.dart';\nimport 'package:test/test.dart';\nvoid main() { test('greets', () => expect(greet('x'), 'Hello, x!')); }\n" >"$d/test/greeter_test.dart"
  ws_rc "$d"
}
qf() { # DIR OS: rules_flutter's README: flutter create's counter app, its widget test, and the desktop app
  local d="$1" os="$2"; mkdir -p "$d/test"; cp -r "$BASE/rules_flutter/e2e/android_modules/lib" "$d/"
  cp "$BASE/rules_flutter/e2e/android_modules/pubspec.yaml" "$BASE/rules_flutter/e2e/android_modules/pubspec.lock" "$d/"
  cat >"$d/MODULE.bazel" <<EOM
module(name = "counter")
bazel_dep(name = "ai_rules_flutter", version = "$FV", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "$DV", repo_name = "rules_dart")
archive_override(
    module_name = "ai_rules_flutter",
    urls = ["$REL/rules_flutter-v$FV/rules_flutter-v$FV.tar.gz"],
    integrity = "$IFLUTTER",
    strip_prefix = "rules_flutter-$FV",
)
archive_override(
    module_name = "ai_rules_dart",
    urls = ["$REL/rules_dart-v$DV/rules_dart-v$DV.tar.gz"],
    integrity = "$IDART",
    strip_prefix = "rules_dart-$DV",
)
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.toolchain(flutter_version = "3.47.7")
flutter.pub(name = "deps", lock = "//:pubspec.lock")
use_repo(flutter, "deps", "flutter_toolchains")
register_toolchains("@flutter_toolchains//:all")
EOM
  cat >"$d/BUILD.bazel" <<EOB
load("@rules_flutter//flutter:defs.bzl", "flutter_application", "flutter_library", "flutter_test")
load("@rules_flutter//flutter:$os.bzl", "flutter_${os}_app")
exports_files(["pubspec.lock"])
flutter_library(name = "lib", package_name = "counter", srcs = glob(["lib/**/*.dart"]), deps = ["@deps//:flutter"])
flutter_application(name = "my_app", package_name = "counter", main = "lib/main.dart", deps = [":lib"])
flutter_test(name = "widget_test", package_name = "counter", main = "test/widget_test.dart", deps = [":lib", "@deps//:flutter", "@deps//:flutter_test"])
flutter_${os}_app(name = "my_app_$os", application = ":my_app")
EOB
  cat >"$d/test/widget_test.dart" <<'EOT'
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:counter/main.dart';

void main() {
  testWidgets('Counter increments smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());
    expect(find.text('0'), findsOneWidget);
    expect(find.text('1'), findsNothing);
    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    expect(find.text('0'), findsNothing);
    expect(find.text('1'), findsOneWidget);
  });
}
EOT
  ws_rc "$d"
  # the README's required settings
  printf 'common --tool_java_language_version=25\ncommon --tool_java_runtime_version=remotejdk_25\nstartup --windows_enable_symlinks\n' >>"$d/.bazelrc"
}
ws_rc() { # the lab's own settings: an output base per workspace, the shared download cache. Nothing else.
  printf 'startup --output_base=%s\ncommon --repository_cache=%s\ncommon --noshow_progress\n' "$(nat "$1.ob")" "$(nat "$RCQ")" >"$1/.bazelrc"; echo 9.3.0 >"$1/.bazelversion"; }

st() { # WS NAME BAZEL-ARGS...: one phase, timed, with a profile and its summary
  local d="$1" n="$2" t0 rc=0 s; shift 2; t0=$(date +%s%N)
  (cd "$d" && bazel "$@" --profile="$(nat "$OUT/$n.gz")" --noslim_profile --experimental_profile_include_target_label) >"$OUT/$n.log" 2>&1 || rc=$?
  s=$(python3 -c "import time;print(f'{time.time()-$t0/1e9:.2f}')")
  say "| $n | $s s | exit $rc | $(grep -E '^INFO: (Analyzed|Elapsed|[0-9]+ process)' "$OUT/$n.log" | sed 's/INFO: //' | tr '\n' ' ' | cut -c1-200) |"
  [ $rc = 0 ] || { tail -60 "$OUT/$n.log"; bad "$n: exit $rc"; return 0; }
  echo "== $n" >>"$OUT/phases.txt"; python3 "$P" "$OUT/$n.gz" 15 | tee -a "$OUT/phases.txt" | head -70
}
inventory() { # WS NAME: what the first result left on disk
  local d="$1" o="$1.ob"
  say "$2: download cache $(du -sm "$RCQ" | cut -f1) MB in $(find "$RCQ/content_addressable" -name file 2>/dev/null | wc -l) files; external/ $(du -sm "$o/external" | cut -f1) MB in $(ls "$o/external" | grep -vc marker) repositories; output base $(du -sm "$o" | cut -f1) MB"
  (cd "$o/external" && for r in $(ls | grep -v '\.marker$'); do echo "$(du -sm "$r" 2>/dev/null | cut -f1) $r"; done | sort -rn | head -40) | tee "$OUT/$2-repos.txt"
  find "$RCQ/content_addressable" -name file -size +1M -printf '%s %h\n' 2>/dev/null | sort -rn | head -20 | awk '{printf "  %6.1f MB %s\n", $1/1e6, $2}'
}
platform() {
  say "$(uname -a | cut -c1-120); $(nproc 2>/dev/null || echo ?) CPUs; mode $MODE"
  if [ "$RUNNER_OS" = Windows ]; then
    powershell -NoProfile -Command "Get-MpComputerStatus | Select-Object RealTimeProtectionEnabled,AntivirusEnabled,IsTamperProtected | Format-List; (Get-MpPreference).ExclusionPath" 2>&1 | head -20 || true
    say "Developer mode (symlinks without admin): $(reg query 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' 2>/dev/null | grep -i AllowDevelopment || echo unknown); admin: $(net session >/dev/null 2>&1 && echo yes || echo no)"
    which bash python cmd 2>&1 | head; echo "BAZEL_SH=${BAZEL_SH:-}; BAZEL_VC=${BAZEL_VC:-}"
  fi
  local t0; t0=$(date +%s%N); mkdir -p "$W/v"; echo 9.3.0 >"$W/v/.bazelversion"; (cd "$W/v" && bazel --output_base="$(nat "$W/v.ob")" version | head -3; bazel --output_base="$(nat "$W/v.ob")" shutdown)
  say "bazelisk + Bazel 9.3.0 + a first server start: $(python3 -c "import time;print(f'{time.time()-$t0/1e9:.2f}')") s"
  IDART=$(integrity "$REL/rules_dart-v$DV/rules_dart-v$DV.tar.gz"); IFLUTTER=$(integrity "$REL/rules_flutter-v$FV/rules_flutter-v$FV.tar.gz")
  echo "IDART=$IDART" >"$W/ids"; echo "IFLUTTER=$IFLUTTER" >>"$W/ids"; cat "$W/ids"
}
dart_flow() {
  . "$W/ids"; local d="$W/d"; qd "$d"; say "| Dart quick start, phase | seconds | result | Bazel says |"; say "|---|---|---|---|"
  st "$d" d1-first-test test //... --test_output=errors
  st "$d" d2-first-run run //:app
  inventory "$d" dart
  echo "String greet(String name) => 'Hi, \$name!';" >"$d/lib/greeter.dart"; sed -i "s/Hello, x/Hi, x/" "$d/test/greeter_test.dart"
  st "$d" d3-edit-body test //... --test_output=errors
  st "$d" d4-tests-again test //... --nocache_test_results
  (cd "$d" && bazel shutdown); st "$d" d5-restart-analysis build --nobuild //...
  (cd "$d" && bazel clean); st "$d" d6-clean-build build //...
  st "$d" d7-tests-after-clean test //...
  (cd "$d" && bazel shutdown)
}
flutter_flow() { # OS
  . "$W/ids"; local d="$W/f" os="$1"; qf "$d" "$os"; say "| Flutter quick start ($os), phase | seconds | result | Bazel says |"; say "|---|---|---|---|"
  st "$d" f1-first-test test //:widget_test --test_output=errors
  st "$d" f2-first-app build //:my_app_$os
  inventory "$d" flutter
  sed -i "s/You have pushed the button this many times:/Pushed:/" "$d/lib/main.dart"
  st "$d" f3-edit-body-test test //:widget_test --test_output=errors
  st "$d" f4-edit-body-app build //:my_app_$os
  st "$d" f5-test-again test //:widget_test --nocache_test_results
  (cd "$d" && bazel shutdown); st "$d" f6-restart-analysis build --nobuild //...
  (cd "$d" && bazel clean); st "$d" f7-clean-build build //:my_app_$os //:widget_test
  (cd "$d" && bazel shutdown)
}
links() { # Windows: Bazel's default (copies, a runfiles manifest only) against what rules_flutter's README asks for, real symlinks and runfiles trees
  . "$W/ids"; local v
  for v in a b; do qd "$W/l$v"; done
  printf 'startup --windows_enable_symlinks\ncommon --enable_runfiles\n' >>"$W/lb/.bazelrc"; cat "$W/lb/.bazelrc"
  for v in a b; do (cd "$W/l$v" && full "links-warm-$v" bazel test //... --test_output=errors); done
  apart "$W/la" "$W/lb"
  ab --name "Windows, Dart quick start: the test again (--nocache_test_results); A Bazel's default, B symlinks and runfiles trees" --pairs 8 --warmup 1 \
    --a "cd $W/la && bazel test //... --nocache_test_results" --b "cd $W/lb && bazel test //... --nocache_test_results"
  cat >"$W/edit.sh" <<'E'
f="$1/lib/greeter.dart"; if grep -q Hello "$f"; then echo "String greet(String name) => 'Hi, \$name!';" >"$f"; sed -i "s/Hello, x/Hi, x/" "$1/test/greeter_test.dart"; else echo "String greet(String name) => 'Hello, \$name!';" >"$f"; sed -i "s/Hi, x/Hello, x/" "$1/test/greeter_test.dart"; fi
E
  ab --name "Windows, Dart quick start: body edit, then the test; A Bazel's default, B symlinks and runfiles trees" --pairs 6 --warmup 1 \
    --prep-a "bash $W/edit.sh $W/la" --prep-b "bash $W/edit.sh $W/lb" --a "cd $W/la && bazel test //..." --b "cd $W/lb && bazel test //..."
  for v in a b; do (cd "$W/l$v" && bazel shutdown); done
}
swift() { # rules_swift 3.1.2 (Bazel 9.3's MODULE.tools) against 3.5.0 (lazy toolchains): the Dart quick start's analysis with a new output base
  . "$W/ids"; local v
  for v in a b; do qd "$W/s$v"; done
  printf 'bazel_dep(name = "rules_swift", version = "3.5.0")\n' >>"$W/sb/MODULE.bazel"
  say "swiftc: $(command -v swiftc || echo none) $(swiftc --version 2>/dev/null | head -1)"
  # the first of each side in this VM, B first so that A's swiftc finds no warm disk from B (B should not run it at all)
  for v in b a; do (cd "$W/s$v" && full "swift-first-$v" bazel build --nobuild //... --profile="$OUT/swift-first-$v.gz"); python3 "$P" "$OUT/swift-first-$v.gz" 6 | head -14; done
  for v in a b; do (cd "$W/s$v" && bazel mod graph 2>/dev/null | grep -m3 -E 'rules_swift@' ; ls "$W/s$v.ob/external" | grep -c swift_local_config || true); done
  apart "$W/sa" "$W/sb"
  cat >"$W/fresh.sh" <<'E'
(cd "$1" && bazel shutdown) >/dev/null 2>&1; rm -rf "$1.ob"; [ -z "${2:-}" ] || { sync; sudo sh -c 'echo 3 >/proc/sys/vm/drop_caches'; }
E
  ab --name "Dart quick start, new output base, analysis (build --nobuild //...); A rules_swift 3.1.2 as Bazel 9.3 brings it, B with bazel_dep rules_swift 3.5.0" --pairs 10 --warmup 1 \
    --prep-a "bash $W/fresh.sh $W/sa" --prep-b "bash $W/fresh.sh $W/sb" --a "cd $W/sa && bazel build --nobuild //..." --b "cd $W/sb && bazel build --nobuild //..."
  ab --name "Dart quick start, new output base and a cold page cache (as on a new CI machine), analysis; A rules_swift 3.1.2, B 3.5.0" --pairs 5 --warmup 0 \
    --prep-a "bash $W/fresh.sh $W/sa cold" --prep-b "bash $W/fresh.sh $W/sb cold" --a "cd $W/sa && bazel build --nobuild //..." --b "cd $W/sb && bazel build --nobuild //..."
  ab --name "Dart quick start, server restart, analysis; A rules_swift 3.1.2, B 3.5.0" --pairs 10 --warmup 1 \
    --prep-a "cd $W/sa && bazel shutdown" --prep-b "cd $W/sb && bazel shutdown" --a "cd $W/sa && bazel build --nobuild //..." --b "cd $W/sb && bazel build --nobuild //..."
  # same outputs: the action graph and the test result
  for v in a b; do (cd "$W/s$v" && full "swift-test-$v" bazel test //... --test_output=errors && bazel aquery //... --output=text 2>/dev/null | grep -v -E '^\s*(Environment|ExecutionInfo|ActionKey)' | sed "s#$W/s$v#WS#g" >"$OUT/swift-aq-$v.txt"); done
  mkdir -p "$SCR/sq-a" "$SCR/sq-b"; cp "$OUT/swift-aq-a.txt" "$SCR/sq-a/aq"; cp "$OUT/swift-aq-b.txt" "$SCR/sq-b/aq"; same "$SCR/sq-a" "$SCR/sq-b" "action graph of the Dart quick start"
  for v in a b; do (cd "$W/s$v" && bazel shutdown); done
}
dartexe() { # how the Dart quick start's exe, its link check and its outlines are built here: command lines, runner, and five body edits
  . "$W/ids"; local d="$W/x" i; qd "$d"
  (cd "$d" && full dx-build bazel build //:app //:greeter_test)
  (cd "$d" && bazel aquery 'mnemonic("DartCompile|DartLinkCheck|DartOutlineStable|DartImportCheck", deps(//:app))' --output=text >"$OUT/dx-aquery.txt" 2>&1) || true
  grep -E '^action|Mnemonic|Command Line|ExecutionInfo|^  Outputs' "$OUT/dx-aquery.txt" | head -60
  awk '/Mnemonic: DartCompile/{p=1} p&&/Command Line/{getline; for(i=0;i<25;i++){print; if(!getline) break}; p=0}' "$OUT/dx-aquery.txt" | cut -c1-240 | head -60
  for i in 1 2 3 4 5; do
    if grep -q Hello "$d/lib/greeter.dart"; then echo "String greet(String name) => 'Hi, \$name! $i';" >"$d/lib/greeter.dart"; else echo "String greet(String name) => 'Hello, \$name! $i';" >"$d/lib/greeter.dart"; fi
    (cd "$d" && bazel build //:app --execution_log_json_file="$(nat "$OUT/dx-exec-$i.json")" --profile="$(nat "$OUT/dx-$i.gz")" >"$OUT/dx-$i.log" 2>&1) || bad "dx-$i"
    python3 - "$OUT/dx-exec-$i.json" <<'P'
import json, sys
t = open(sys.argv[1]).read()
dec = json.JSONDecoder(); i = 0; rows = []
while i < len(t):
    while i < len(t) and t[i] in " \r\n\t": i += 1
    if i >= len(t): break
    o, i = dec.raw_decode(t, i)
    m = o.get("metrics", {}); tot = m.get("totalTime", "")
    rows.append((o.get("mnemonic"), o.get("runner"), tot, m.get("processTime", ""), (o.get("progressMessage") or "")[:70]))
for r in rows: print("  ", *r)
P
  done
  (cd "$d" && bazel shutdown)
}
flutter_linux() { flutter_flow linux; }
flutter_windows() { flutter_flow windows; }
smoke_() { python3 -m py_compile "$P"; bash -n "$HEAD/.optlab/run.sh"; platform; }
SMOKE_LIMIT=300 smoke smoke_
case "$MODE" in
  linux) section dart dart_flow; section flutter flutter_linux ;;
  windows-dart) section dart dart_flow; section links links ;;
  windows-flutter) section dartexe dartexe; section flutter flutter_windows ;;
  linux-swift) section swift swift; section dartexe dartexe ;;
esac
finish
