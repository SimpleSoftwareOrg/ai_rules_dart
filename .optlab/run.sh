#!/usr/bin/env bash
# Settings a user's .bazelrc could carry, measured on the READMEs' quick starts with the released archives (rules_dart v0.45.0,
# rules_flutter v0.51.0): flutter create's counter app with its widget test, and the Dart quick start. Each variant is a copy of the
# workspace with one more .bazelrc line and its own output base; all share one repository cache (downloads and repo contents).
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
MODE=$(cat "$HEAD/.optlab/mode")
P="$HEAD/.optlab/prof.py"; DV=0.45.0; FV=0.51.0; REL=https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download
W="$SCR/q"; mkdir -p "$W"; RCQ="$W/rc"

integrity() { curl -fsSL -o "$W/a.tgz" "$1"; echo "sha256-$(openssl dgst -sha256 -binary "$W/a.tgz" | base64 | tr -d '\n')"; }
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
  printf "import 'package:greeter/greeter.dart';\nimport 'package:test/test.dart';\nvoid main() { test('greets', () => expect(greet('x'), startsWith('H'))); }\n" >"$d/test/greeter_test.dart"
  ws_rc "$d"
}
qf() { # DIR: rules_flutter's README: flutter create's counter app and its widget test
  local d="$1"; mkdir -p "$d/test"; cp -r "$BASE/rules_flutter/e2e/android_modules/lib" "$d/"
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
exports_files(["pubspec.lock"])
flutter_library(name = "lib", package_name = "counter", srcs = glob(["lib/**/*.dart"]), deps = ["@deps//:flutter"])
flutter_application(name = "my_app", package_name = "counter", main = "lib/main.dart", deps = [":lib"])
flutter_test(name = "widget_test", package_name = "counter", main = "test/widget_test.dart", deps = [":lib", "@deps//:flutter", "@deps//:flutter_test"])
EOB
  cat >"$d/test/widget_test.dart" <<'EOT'
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:counter/main.dart';

void main() {
  testWidgets('Counter increments smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const MyApp());
    expect(find.text('0'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);
  });
}
EOT
  ws_rc "$d"
  printf 'common --tool_java_language_version=25\ncommon --tool_java_runtime_version=remotejdk_25\n' >>"$d/.bazelrc"
}
ws_rc() { printf 'startup --output_base=%s\ncommon --repository_cache=%s\ncommon --noshow_progress\n' "$1.ob" "$RCQ" >"$1/.bazelrc"; echo 9.3.0 >"$1/.bazelversion"; }
variant() { # SRC DST LINE...: DST is a copy of SRC's sources with LINEs added to its .bazelrc (startup lines first)
  local s="$1" d="$2"; shift 2; rm -rf "$d"; mkdir -p "$d"
  (cd "$s" && tar cf - --exclude='bazel-*' .) | (cd "$d" && tar xf -)
  { for l in "$@"; do case "$l" in startup*) echo "$l" ;; esac; done
    sed "s#$s.ob#$d.ob#" "$s/.bazelrc"
    for l in "$@"; do case "$l" in startup*) ;; *) echo "$l" ;; esac; done; } >"$d/.bazelrc.new"
  mv "$d/.bazelrc.new" "$d/.bazelrc"; echo "== $d/.bazelrc"; cat "$d/.bazelrc"
}
# edits that flip between two states (cache hits once both states are cached)
cat >"$W/fedit.sh" <<'E'
f="$1/lib/main.dart"; if grep -q 'You have pushed the button this many times:' "$f"; then sed -i 's/You have pushed the button this many times:/Pushed:/' "$f"; else sed -i 's/Pushed:/You have pushed the button this many times:/' "$f"; fi
E
cat >"$W/dedit.sh" <<'E'
f="$1/lib/greeter.dart"; if grep -q Hello "$f"; then echo "String greet(String name) => 'Hi, \$name!';" >"$f"; else echo "String greet(String name) => 'Hello, \$name!';" >"$f"; fi
E
down() { local d; for d in "$@"; do (cd "$d" && bazel shutdown) >/dev/null 2>&1 || true; done; }

# edits never seen before: a new text each time, so a cache cannot hold the result
cat >"$W/fnew.sh" <<'E'
f="$1/lib/main.dart"; n=$(date +%s%N); sed -i -E "s/(You have pushed the button this many times|Pushed( [0-9]+)?):/Pushed $n:/" "$f"; grep -q "Pushed $n:" "$f"
E
cat >"$W/dnew.sh" <<'E'
echo "String greet(String name) => 'Hello, \$name! $(date +%s%N)';" >"$1/lib/greeter.dart"
E
gone() { local d; for d in "$@"; do (cd "${d%.ob}" && bazel shutdown) >/dev/null 2>&1 || true; chmod -R u+w "$d" 2>/dev/null || true; rm -rf "$d"; done; }
GC='common --experimental_disk_cache_gc_max_size=5G'
smoke_() {
  python3 -m py_compile "$P" "$AB"; bash -n "$HEAD/.optlab/run.sh"
  say "$(uname -a | cut -c1-100); $(nproc) CPUs; $(free -g | awk '/Mem/{print $2" GB"}'); mode $MODE"
  IDART=$(integrity "$REL/rules_dart-v$DV/rules_dart-v$DV.tar.gz"); IFLUTTER=$(integrity "$REL/rules_flutter-v$FV/rules_flutter-v$FV.tar.gz")
  echo "IDART=$IDART" >"$W/ids"; echo "IFLUTTER=$IFLUTTER" >>"$W/ids"; cat "$W/ids"
}
fill() {
  . "$W/ids"; qf "$W/f"; qd "$W/d"
  (cd "$W/f" && last 4 bazel test //:widget_test) || { bad "flutter fill"; return 1; }
  (cd "$W/d" && last 4 bazel test //:greeter_test) || { bad "dart fill"; return 1; }
  down "$W/f" "$W/d"
}
editcost() { # what a disk cache costs on edits it cannot serve (every edit new)
  variant "$W/f" "$W/fa"; variant "$W/f" "$W/fd" "common --disk_cache=$W/dc" "$GC"
  ab --name "Flutter counter: a new body edit, then the widget test; A README, B + --disk_cache (writes every result, never a hit on the edit)" --pairs 10 --warmup 1 \
    --prep-a "bash $W/fnew.sh $W/fa" --prep-b "bash $W/fnew.sh $W/fd" --a "cd $W/fa && bazel test //:widget_test" --b "cd $W/fd && bazel test //:widget_test"
  down "$W/fa" "$W/fd"
  variant "$W/d" "$W/da"; variant "$W/d" "$W/dd" "common --disk_cache=$W/dcd" "$GC"
  ab --name "Dart quick start: a new body edit, then the test; A README, B + --disk_cache" --pairs 10 --warmup 1 \
    --prep-a "bash $W/dnew.sh $W/da" --prep-b "bash $W/dnew.sh $W/dd" --a "cd $W/da && bazel test //:greeter_test" --b "cd $W/dd && bazel test //:greeter_test"
  ab --name "Dart quick start: an edit undone (the state before the last edit), then the test; A README, B + --disk_cache" --pairs 10 --warmup 1 \
    --prep-a "bash $W/dedit.sh $W/da" --prep-b "bash $W/dedit.sh $W/dd" --a "cd $W/da && bazel test //:greeter_test" --b "cd $W/dd && bazel test //:greeter_test"
  down "$W/da" "$W/dd"
  say "disk caches: flutter $(du -sm "$W/dc" | cut -f1) MB, dart $(du -sm "$W/dcd" | cut -f1) MB"
}
firstcost() { # a new checkout's first test: A no disk cache, B an empty one (writing costs), C a filled one (a second checkout or worktree)
  variant "$W/f" "$W/fn"; variant "$W/f" "$W/fe" "common --disk_cache=$W/dce" "$GC"
  ab --name "Flutter counter: a new output base, first widget test (repository cache warm); A README, B + an empty --disk_cache" --pairs 5 --warmup 0 \
    --prep-a "gone $W/fn.ob" --prep-b "gone $W/fe.ob; rm -rf $W/dce" --a "cd $W/fn && bazel test //:widget_test" --b "cd $W/fe && bazel test //:widget_test"
  variant "$W/f" "$W/ff" "common --disk_cache=$W/dcf" "$GC"; (cd "$W/ff" && bazel test //:widget_test >/dev/null 2>&1) || bad "fill dcf"
  ab --name "Flutter counter: a new output base, first widget test; A README, B + a --disk_cache another checkout filled" --pairs 5 --warmup 0 \
    --prep-a "gone $W/fn.ob" --prep-b "gone $W/ff.ob" --a "cd $W/fn && bazel test //:widget_test" --b "cd $W/ff && bazel test //:widget_test"
  (cd "$W/ff" && bazel test //:widget_test 2>&1 | grep -E 'processes|cache hit') || true
  gone "$W/fn.ob" "$W/fe.ob" "$W/ff.ob"
}
export -f gone
SMOKE_LIMIT=240 smoke smoke_; export SECTION_LIMIT=1100
case "$MODE" in
  settings2) section fill fill; section editcost editcost fill; section firstcost firstcost fill ;;
esac
finish
