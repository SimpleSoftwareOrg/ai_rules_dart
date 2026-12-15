#!/usr/bin/env bash
# What the Dart quick start puts into a --disk_cache (97-100 MB after a dozen edits in settings2): released rules_dart v0.45.0, the
# README's library, binary and package:test test. Every step with an execution log; dc.py maps each cas blob to the action output it
# is, and shows what each step adds. Then the same with the counter app's widget test (rules_flutter v0.51.0) for comparison.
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

cat >"$W/dnew.sh" <<'E'
echo "String greet(String name) => 'Hello, \$name! $(date +%s%N)';" >"$1/lib/greeter.dart"
E
cat >"$W/fnew.sh" <<'E'
f="$1/lib/main.dart"; n=$(date +%s%N); sed -i -E "s/(You have pushed the button this many times|Pushed( [0-9]+)?):/Pushed $n:/" "$f"; grep -q "Pushed $n:" "$f"
E
smoke_() {
  python3 -m py_compile "$P" "$AB" "$HEAD/.optlab/dc.py"; bash -n "$HEAD/.optlab/run.sh"
  say "$(uname -a | cut -c1-100); $(nproc) CPUs; $(free -g | awk '/Mem/{print $2" GB"}'); mode $MODE"
  IDART=$(integrity "$REL/rules_dart-v$DV/rules_dart-v$DV.tar.gz"); IFLUTTER=$(integrity "$REL/rules_flutter-v$FV/rules_flutter-v$FV.tar.gz")
  echo "IDART=$IDART" >"$W/ids"; echo "IFLUTTER=$IFLUTTER" >>"$W/ids"; cat "$W/ids"
}
snap() { # DC N STEP: the cas listing after a step
  mkdir -p "$OUT/snap-$(basename "$1")"; find "$1/cas" -type f -printf '%s %p\n' >"$OUT/snap-$(basename "$1")/$2-$3.lst"
  say "  after $3: disk cache $(du -sm "$1" | cut -f1) MB, cas $(find "$1/cas" -type f | wc -l) blobs, ac $(find "$1/ac" -type f | wc -l) entries"
}
lg() { # WS DC N STEP CMD...: one command with an execution log
  local d="$1" dc="$2" n="$3" st="$4"; shift 4
  (cd "$d" && last 3 bazel "$@" --disk_cache="$dc" --execution_log_json_file="$OUT/x-$(basename "$dc")/$n-$st.json") || bad "$st"
  snap "$dc" "$n" "$st"
}
dart_dc() {
  . "$W/ids"; qd "$W/d"; local dc="$W/dcd"; mkdir -p "$OUT/x-dcd"
  lg "$W/d" "$dc" 1 build-app build //:app
  lg "$W/d" "$dc" 2 test test //:greeter_test
  lg "$W/d" "$dc" 3 run-app run //:app
  for i in 4 5 6; do bash "$W/dnew.sh" "$W/d"; lg "$W/d" "$dc" "$i" "edit-test" test //:greeter_test; done
  bash "$W/dnew.sh" "$W/d"; lg "$W/d" "$dc" 7 edit-app build //:app
  python3 "$HEAD/.optlab/dc.py" "$dc" "$OUT/snap-dcd" "$OUT"/x-dcd/*.json | tee "$OUT/dc-dart.txt"
  (cd "$W/d" && bazel cquery --output=files //:greeter_test //:app 2>/dev/null; bazel info output_base) || true
  ls -la "$(cd "$W/d" && bazel info bazel-bin)" | head -30 || true
  (cd "$W/d" && bazel shutdown) || true
}
flutter_dc() {
  . "$W/ids"; qf "$W/f"; local dc="$W/dcf"; mkdir -p "$OUT/x-dcf"
  lg "$W/f" "$dc" 1 test test //:widget_test
  for i in 2 3; do bash "$W/fnew.sh" "$W/f"; lg "$W/f" "$dc" "$i" "edit-test" test //:widget_test; done
  python3 "$HEAD/.optlab/dc.py" "$dc" "$OUT/snap-dcf" "$OUT"/x-dcf/*.json | tee "$OUT/dc-flutter.txt"
  (cd "$W/f" && bazel shutdown) || true
}
SMOKE_LIMIT=240 smoke smoke_; export SECTION_LIMIT=1100
case "$MODE" in
  dcache) section dart dart_dc; section flutter flutter_dc ;;
esac
finish
