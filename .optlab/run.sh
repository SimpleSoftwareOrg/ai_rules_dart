#!/usr/bin/env bash
# Windows: settings that skip Bazel's own file-system scans on a debug edit of the counter desktop app (rules_flutter's README,
# released archives). Each variant is a copy of the workspace with one more .bazelrc line and its own output base.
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
MODE=$(cat "$HEAD/.optlab/mode")
B="$HEAD/.optlab/bundle.py"
P="$HEAD/.optlab/prof.py"; DV=0.45.0; FV=0.51.0; REL=https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download
if [ "$RUNNER_OS" = Windows ]; then W=C:/q; else W="$SCR/q"; fi # short paths on Windows
mkdir -p "$W"; RCQ="$W/rc"
nat() { if [ "$RUNNER_OS" = Windows ]; then cygpath -m "$1"; else echo "$1"; fi; }

integrity() { # URL: the archive's integrity, as its release notes carry it
  curl -fsSL -o "$W/a.tgz" "$1"; echo "sha256-$(openssl dgst -sha256 -binary "$W/a.tgz" | base64 | tr -d '\n')"; }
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


ed() { local f="$1/lib/main.dart"; if grep -q 'Pushed A:' "$f"; then sed -i 's/Pushed A:/Pushed B:/' "$f"; elif grep -q 'Pushed B:' "$f"; then sed -i 's/Pushed B:/Pushed A:/' "$f"; else sed -i 's/You have pushed the button this many times:/Pushed A:/' "$f"; fi; }
variant() { # SRC DST LINE...
  local s="$1" d="$2"; shift 2; rm -rf "$d"; mkdir -p "$d"
  (cd "$s" && tar cf - --exclude='bazel-*' .) | (cd "$d" && tar xf -)
  { sed "s#$(nat "$s.ob")#$(nat "$d.ob")#" "$s/.bazelrc"; for l in "$@"; do echo "$l"; done; } >"$d/.bazelrc.new"; mv "$d/.bazelrc.new" "$d/.bazelrc"; echo "== $d"; cat "$d/.bazelrc"
}
cat >"$W/ed.sh" <<'E'
f="$1/lib/main.dart"; if grep -q 'Pushed A:' "$f"; then sed -i 's/Pushed A:/Pushed B:/' "$f"; elif grep -q 'Pushed B:' "$f"; then sed -i 's/Pushed B:/Pushed A:/' "$f"; else sed -i 's/You have pushed the button this many times:/Pushed A:/' "$f"; fi
E
winsettings() {
  . "$W/ids"; local d="$W/f" v; qf "$d" windows
  variant "$d" "$W/fx" 'common --noexperimental_check_output_files'
  variant "$d" "$W/fw" 'common --watchfs'
  variant "$d" "$W/fe" 'common --noexperimental_check_external_repository_files'
  for v in f fx fw fe; do (cd "$W/$v" && last 3 bazel build -c dbg //:my_app_windows) || bad "fill $v"; done
  for v in x w e; do
    ab --name "Windows counter app: body edit, then bazel build -c dbg; A README, B + $(tail -1 "$W/f$v/.bazelrc")" --pairs 10 --warmup 1 \
      --prep-a "bash $W/ed.sh $W/f" --prep-b "bash $W/ed.sh $W/f$v" --a "cd $W/f && bazel build -c dbg //:my_app_windows" --b "cd $W/f$v && bazel build -c dbg //:my_app_windows"
  done
  ab --name "Windows counter app: nothing changed, bazel build -c dbg; A README, B + --noexperimental_check_output_files" --pairs 10 --warmup 1 \
    --a "cd $W/f && bazel build -c dbg //:my_app_windows" --b "cd $W/fx && bazel build -c dbg //:my_app_windows"
  for v in f fx fw fe; do (cd "$W/$v" && bazel shutdown) || true; done
}
smoke_() { python3 -m py_compile "$P"; bash -n "$HEAD/.optlab/run.sh"; platform; }
SMOKE_LIMIT=300 smoke smoke_; export SECTION_LIMIT=1500
case "$MODE" in
  windows-settings) section winsettings winsettings ;;
esac
finish
