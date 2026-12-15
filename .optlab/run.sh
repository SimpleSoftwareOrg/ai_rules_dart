#!/usr/bin/env bash
# The Flutter SDK package spokes (deps__flutter, deps__flutter_test, ...) and the asset tool copy their sources file by file from
# the checksummed SDK source, and each read and readdir watches its file: about 1,000 watched files per spoke. B reads with
# watch = "no". On Windows the deps__flutter fetch took 27 s (Linux 6.2 s) and the asset tool 21.9 s (Linux 2.8 s) in 49446176367.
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
P="$HEAD/.optlab/prof.py"; DV=0.45.0; FV=0.51.0; REL=https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download
if [ "$RUNNER_OS" = Windows ]; then W=C:/q; else W="$SCR/q"; fi # short paths on Windows
mkdir -p "$W"; RCQ="$W/rc"
nat() { if [ "$RUNNER_OS" = Windows ]; then cygpath -m "$1"; else echo "$1"; fi; }

platform() {
  say "$(uname -a | cut -c1-120); $(nproc 2>/dev/null || echo ?) CPUs; mode $MODE"
  if [ "$RUNNER_OS" = Windows ]; then
    powershell -NoProfile -Command "Get-MpComputerStatus | Select-Object RealTimeProtectionEnabled,AntivirusEnabled,IsTamperProtected | Format-List; (Get-MpPreference).ExclusionPath" 2>&1 | head -20 || true
    say "Developer mode (symlinks without admin): $(reg query 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' 2>/dev/null | grep -i AllowDevelopment || echo unknown); admin: $(net session >/dev/null 2>&1 && echo yes || echo no)"
    which bash python cmd 2>&1 | head; echo "BAZEL_SH=${BAZEL_SH:-}; BAZEL_VC=${BAZEL_VC:-}"
  fi
  local t0; t0=$(date +%s%N); mkdir -p "$W/v"; echo 9.3.0 >"$W/v/.bazelversion"; (cd "$W/v" && bazel --output_base="$(nat "$W/v.ob")" version | head -3; bazel --output_base="$(nat "$W/v.ob")" shutdown)
  say "bazelisk + Bazel 9.3.0 + a first server start: $(python3 -c "import time;print(f'{time.time()-$t0/1e9:.2f}')") s"
}

st() { # WS NAME BAZEL-ARGS...: one phase, timed, with a profile and its summary
  local d="$1" n="$2" t0 rc=0 s; shift 2; t0=$(date +%s%N)
  (cd "$d" && bazel "$@" --profile="$(nat "$OUT/$n.gz")" --noslim_profile --experimental_profile_include_target_label) >"$OUT/$n.log" 2>&1 || rc=$?
  s=$(python3 -c "import time;print(f'{time.time()-$t0/1e9:.2f}')")
  say "| $n | $s s | exit $rc | $(grep -E '^INFO: (Analyzed|Elapsed|[0-9]+ process)' "$OUT/$n.log" | sed 's/INFO: //' | tr '\n' ' ' | cut -c1-200) |"
  [ $rc = 0 ] || { tail -60 "$OUT/$n.log"; bad "$n: exit $rc"; return 0; }
  python3 "$P" "$OUT/$n.gz" 15 | head -40
}
qf() { # DIR CHECKOUT: rules_flutter's README quick start (the counter app, its widget test) on CHECKOUT's rules
  local d="$1" R; R=$(nat "$2"); mkdir -p "$d/test"; cp -r "$BASE/rules_flutter/e2e/android_modules/lib" "$d/"
  cp "$BASE/rules_flutter/e2e/android_modules/pubspec.yaml" "$BASE/rules_flutter/e2e/android_modules/pubspec.lock" "$d/"
  cat >"$d/MODULE.bazel" <<EOM
module(name = "counter")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_flutter", path = "$R/rules_flutter")
local_path_override(module_name = "ai_rules_dart", path = "$R/rules_dart")
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.toolchain(flutter_version = "3.47.7")
flutter.pub(name = "deps", lock = "//:pubspec.lock")
use_repo(flutter, "deps", "flutter_toolchains")
register_toolchains("@flutter_toolchains//:all")
EOM
  cat >"$d/BUILD.bazel" <<'EOB'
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
  echo 9.3.0 >"$d/.bazelversion"
  printf 'startup --output_base=%s\nstartup --windows_enable_symlinks\ncommon --repository_cache=%s\ncommon --repo_contents_cache=\ncommon --noshow_progress\ncommon --tool_java_language_version=25\ncommon --tool_java_runtime_version=remotejdk_25\n' "$(nat "$d.ob")" "$(nat "$RCQ")" >"$d/.bazelrc"
}
SP="@@ai_rules_flutter++flutter+deps__flutter"
ST="@@ai_rules_flutter++flutter+flutter_assets_tool"
sums() { # OB: a digest of every file of the SDK package spokes and the asset tool, and their marker files' watched-input counts
  local o="$1/external" r
  for r in $(ls "$o" | grep -E '^ai_rules_flutter\+\+flutter\+(deps__(flutter|flutter_test|flutter_driver|flutter_localizations|sky_engine|integration_test|flutter_web_plugins)|flutter_assets_tool)$'); do
    echo "$r $(cd "$o/$r" && find -L . -type f | sort | tr '\n' '\0' | xargs -0 sha256sum | sha256sum | cut -c1-16)"
  done
}
marks() { local o="$1/external" r; for r in $(ls "$o" | grep -E 'deps__flutter$|deps__flutter_test$|flutter_assets_tool$'); do
  echo "$r: $(grep -c '^FILE:' "$o/@$r.marker" 2>/dev/null || grep -c 'FILE:' "$o/$r.marker" 2>/dev/null || echo ?) FILE entries, $(grep -c 'DIRENTS:' "$o/@$r.marker" 2>/dev/null || grep -c 'DIRENTS:' "$o/$r.marker" 2>/dev/null || echo ?) DIRENTS entries"; done; }
sdkw() {
  local v d; for v in a b; do [ $v = a ] && R="$BASE" || R="$HEAD"; qf "$W/f$v" "$R"; done
  grep -n override "$W/fa/MODULE.bazel" "$W/fb/MODULE.bazel"
  for v in b a; do st "$W/f$v" "fill-$v" build --nobuild //:widget_test; done
  for v in a b; do say "side $v:"; marks "$W/f$v.ob" | tee -a "$GITHUB_STEP_SUMMARY"; ls "$W/f$v.ob/external" | grep -i marker | head -3; done
  apart "$W/fa" "$W/fb"
  ab --name "Windows: bazel fetch --force of deps__flutter (package:flutter, from the SDK source); A main, B no watch per file" --pairs 6 --warmup 1 \
    --a "cd $W/fa && bazel fetch --force --repo=$SP" --b "cd $W/fb && bazel fetch --force --repo=$SP"
  ab --name "Windows: bazel fetch --force of the asset tool sources; A main, B no watch per file" --pairs 5 --warmup 1 \
    --a "cd $W/fa && bazel fetch --force --repo=$ST" --b "cd $W/fb && bazel fetch --force --repo=$ST"
  ab --name "Windows: server restart, then analysis of the widget test (up-to-date checks of every repository); A main, B no watch per file" --pairs 6 --warmup 1 \
    --prep-a "cd $W/fa && bazel shutdown" --prep-b "cd $W/fb && bazel shutdown" \
    --a "cd $W/fa && bazel build --nobuild //:widget_test" --b "cd $W/fb && bazel build --nobuild //:widget_test"
  for v in a b; do sums "$W/f$v.ob" >"$SCR/sum-$v"; done; cat "$SCR/sum-a"
  same "$SCR/sum-a" "$SCR/sum-b" "files of the SDK package spokes and the asset tool"
  for v in a b; do (cd "$W/f$v" && full "test-$v" bazel test //:widget_test --test_output=errors) && say "widget test $v: green" || bad "widget test $v"; (cd "$W/f$v" && bazel shutdown); done
}
smoke_() { python3 -m py_compile "$P"; bash -n "$HEAD/.optlab/run.sh"; platform; }
SMOKE_LIMIT=300 smoke smoke_
section sdkw sdkw
finish
