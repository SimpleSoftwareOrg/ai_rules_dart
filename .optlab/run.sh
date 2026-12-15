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
# edits that flip between two states, so every timed run has a real change
cat >"$W/fedit.sh" <<'E'
f="$1/lib/main.dart"; if grep -q 'You have pushed the button this many times:' "$f"; then sed -i 's/You have pushed the button this many times:/Pushed:/' "$f"; else sed -i 's/Pushed:/You have pushed the button this many times:/' "$f"; fi
E
cat >"$W/dedit.sh" <<'E'
f="$1/lib/greeter.dart"; if grep -q Hello "$f"; then echo "String greet(String name) => 'Hi, \$name!';" >"$f"; else echo "String greet(String name) => 'Hello, \$name!';" >"$f"; fi
E
down() { local d; for d in "$@"; do (cd "$d" && bazel shutdown) >/dev/null 2>&1 || true; done; }

smoke_() {
  python3 -m py_compile "$P" "$AB"; bash -n "$HEAD/.optlab/run.sh"
  say "$(uname -a | cut -c1-100); $(nproc) CPUs; $(free -g | awk '/Mem/{print $2" GB"}'); mode $MODE"
  mkdir -p "$W/v"; echo 9.3.0 >"$W/v/.bazelversion"
  # the defaults of Bazel 9.3.0 for every flag in question
  (cd "$W/v" && bazel --output_base="$W/v.ob" help build --long 2>/dev/null) >"$OUT/help-build.txt" || true
  grep -E -A1 -- '--\[no\](experimental_check_external_repository_files|experimental_check_output_files|legacy_external_runfiles|incompatible_strict_action_env|reuse_sandbox_directories|experimental_inmemory_dotd_files|experimental_inmemory_jdeps_files|build_runfile_links|experimental_inprocess_symlink_creation|experimental_repository_cache_hardlinks|worker_multiplex|worker_sandboxing|experimental_shrink_worker_pool|experimental_split_xml_generation|zip_undeclared_test_outputs|incompatible_exclude_starlark_flags_from_exec_config|experimental_remote_cache_compression|remote_cache_compression|experimental_worker_for_repo_fetching)|--(disk_cache|repository_cache|repo_contents_cache|jobs|experimental_disk_cache_gc_max_size|disk_cache_gc_max_size|remote_cache_compression|experimental_remote_cache_compression_threshold|remote_download_outputs|experimental_sandbox_async_tree_delete_idle_threads|experimental_worker_for_repo_fetching|http_max_parallel_downloads)[ =]' "$OUT/help-build.txt" | grep -v '^--$' | cut -c1-200 | tee "$OUT/defaults.txt" || true
  (cd "$W/v" && bazel --output_base="$W/v.ob" help startup_options 2>/dev/null) | grep -E -A1 -- '--(digest_function|host_jvm_args|max_idle_secs)' | cut -c1-200 || true
  (cd "$W/v" && bazel --output_base="$W/v.ob" shutdown) || true
  IDART=$(integrity "$REL/rules_dart-v$DV/rules_dart-v$DV.tar.gz"); IFLUTTER=$(integrity "$REL/rules_flutter-v$FV/rules_flutter-v$FV.tar.gz")
  echo "IDART=$IDART" >"$W/ids"; echo "IFLUTTER=$IFLUTTER" >>"$W/ids"; cat "$W/ids"
}

fill() { # the README's workspaces, first test each (downloads into the shared repository cache)
  . "$W/ids"; qf "$W/f"; qd "$W/d"
  (cd "$W/f" && last 4 bazel test //:widget_test) || { bad "flutter fill"; return 1; }
  (cd "$W/d" && last 4 bazel test //:greeter_test) || { bad "dart fill"; return 1; }
  down "$W/f" "$W/d"
  say "repository cache after both: $(du -sm "$RCQ" | cut -f1) MB; output bases $(du -sm "$W/f.ob" | cut -f1) / $(du -sm "$W/d.ob" | cut -f1) MB; external files: flutter $(find -L "$W/f.ob/external" -type f 2>/dev/null | wc -l), dart $(find -L "$W/d.ob/external" -type f 2>/dev/null | wc -l)"
}

extfiles() { # --noexperimental_check_external_repository_files: no stat of every external file at the start of a command
  variant "$W/f" "$W/fa"; variant "$W/f" "$W/fx" 'common --noexperimental_check_external_repository_files'
  variant "$W/d" "$W/da"; variant "$W/d" "$W/dx" 'common --noexperimental_check_external_repository_files'
  ab --name "Flutter counter: body edit, then the widget test; A README settings, B + --noexperimental_check_external_repository_files" --pairs 10 --warmup 1 \
    --prep-a "bash $W/fedit.sh $W/fa" --prep-b "bash $W/fedit.sh $W/fx" --a "cd $W/fa && bazel test //:widget_test" --b "cd $W/fx && bazel test //:widget_test"
  ab --name "Flutter counter: the widget test again, nothing changed; A README, B + --noexperimental_check_external_repository_files" --pairs 12 --warmup 1 \
    --a "cd $W/fa && bazel test //:widget_test" --b "cd $W/fx && bazel test //:widget_test"
  ab --name "Flutter counter: server restart, then the widget test (cached); A README, B + --noexperimental_check_external_repository_files" --pairs 6 --warmup 1 \
    --prep-a "cd $W/fa && bazel shutdown" --prep-b "cd $W/fx && bazel shutdown" --a "cd $W/fa && bazel test //:widget_test" --b "cd $W/fx && bazel test //:widget_test"
  down "$W/fa" "$W/fx"
  ab --name "Dart quick start: body edit, then the test; A README, B + --noexperimental_check_external_repository_files" --pairs 10 --warmup 1 \
    --prep-a "bash $W/dedit.sh $W/da" --prep-b "bash $W/dedit.sh $W/dx" --a "cd $W/da && bazel test //:greeter_test" --b "cd $W/dx && bazel test //:greeter_test"
  down "$W/da" "$W/dx"
}

diskcache() { # --disk_cache after `bazel clean` (a second checkout or worktree behaves the same), its cost on an edit, and compression
  variant "$W/f" "$W/fa"; variant "$W/f" "$W/fd" "common --disk_cache=$W/dc"
  local z; z=$(grep -oE '\[no\](experimental_)?remote_cache_compression\b' "$OUT/help-build.txt" | head -1 | sed 's/\[no\]//') || true; [ -n "$z" ] || z=remote_cache_compression
  variant "$W/f" "$W/fz" "common --disk_cache=$W/dcz" "common --$z"
  ab --name "Flutter counter: bazel clean, then the widget test; A README, B + --disk_cache (filled by the warm-up)" --pairs 5 --warmup 0 \
    --prep-a "cd $W/fa && bazel clean" --prep-b "cd $W/fd && bazel clean" --a "cd $W/fa && bazel test //:widget_test" --b "cd $W/fd && bazel test //:widget_test"
  say "disk cache: $(du -sm "$W/dc" | cut -f1) MB in $(find "$W/dc" -type f | wc -l) files"
  ab --name "Flutter counter: body edit, then the widget test; A README, B + --disk_cache (each edit writes to it)" --pairs 10 --warmup 1 \
    --prep-a "bash $W/fedit.sh $W/fa" --prep-b "bash $W/fedit.sh $W/fd" --a "cd $W/fa && bazel test //:widget_test" --b "cd $W/fd && bazel test //:widget_test"
  down "$W/fa"
  ab --name "Flutter counter: bazel clean, then the widget test; A --disk_cache, B --disk_cache + --$z" --pairs 5 --warmup 0 \
    --prep-a "cd $W/fd && bazel clean" --prep-b "cd $W/fz && bazel clean" --a "cd $W/fd && bazel test //:widget_test" --b "cd $W/fz && bazel test //:widget_test"
  say "disk cache: plain $(du -sm "$W/dc" | cut -f1) MB, with --$z $(du -sm "$W/dcz" | cut -f1) MB"
  down "$W/fd" "$W/fz"
}

blake() { # startup --digest_function=blake3: Bazel hashes every input and output with BLAKE3 instead of SHA-256
  variant "$W/f" "$W/fa"; variant "$W/f" "$W/fk" 'startup --digest_function=blake3'
  ab --name "Flutter counter: body edit, then the widget test; A README (SHA-256), B startup --digest_function=blake3" --pairs 10 --warmup 1 \
    --prep-a "bash $W/fedit.sh $W/fa" --prep-b "bash $W/fedit.sh $W/fk" --a "cd $W/fa && bazel test //:widget_test" --b "cd $W/fk && bazel test //:widget_test"
  ab --name "Flutter counter: bazel clean + server restart, then the widget test; A SHA-256, B blake3" --pairs 5 --warmup 0 \
    --prep-a "cd $W/fa && bazel clean && bazel shutdown" --prep-b "cd $W/fk && bazel clean && bazel shutdown" --a "cd $W/fa && bazel test //:widget_test" --b "cd $W/fk && bazel test //:widget_test"
  down "$W/fa" "$W/fk"
}

hardlinks() { # --experimental_repository_cache_hardlinks: a fetch with a warm download cache and no contents cache (after a rules upgrade)
  variant "$W/f" "$W/fh0" 'common --repo_contents_cache='; variant "$W/f" "$W/fh1" 'common --repo_contents_cache=' 'common --experimental_repository_cache_hardlinks'
  ab --name "Flutter counter: new output base, fetch for the widget test (download cache warm, no contents cache); A plain, B --experimental_repository_cache_hardlinks" --pairs 4 --warmup 0 \
    --prep-a "cd $W/fh0 && bazel shutdown; rm -rf $W/fh0.ob" --prep-b "cd $W/fh1 && bazel shutdown; rm -rf $W/fh1.ob" \
    --a "cd $W/fh0 && bazel build --nobuild //:widget_test" --b "cd $W/fh1 && bazel build --nobuild //:widget_test"
  say "external/: plain $(du -sm "$W/fh0.ob/external" | cut -f1) MB, hardlinks $(du -sm "$W/fh1.ob/external" | cut -f1) MB (du counts a hardlinked file once per tree)"
  down "$W/fh0" "$W/fh1"
}

SMOKE_LIMIT=240 smoke smoke_; export SECTION_LIMIT=900
case "$MODE" in
  settings) section fill fill; section extfiles extfiles fill; section diskcache diskcache fill; section blake blake fill; section hardlinks hardlinks fill ;;
esac
finish
