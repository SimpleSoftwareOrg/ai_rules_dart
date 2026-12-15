#!/usr/bin/env bash
# What a first Flutter widget test fetches and never uses: the primary flutter_toolchain names the release gen_snapshot (in the
# release desktop engine), the desktop engine, the Linux sysroot and the product platform dill; B leaves them to the lazy
# sub-toolchains that only the rules using them declare. Fresh runner: empty download cache and new output base per sample.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
P="$HEAD/.optlab/prof.py"; S="$HEAD/.optlab/fresh.py"; W="$SCR/q"; mkdir -p "$W"
qf() { # DIR CHECKOUT: rules_flutter's README quick start (flutter create's counter app, its widget test, the Linux app) on CHECKOUT's rules
  local d="$1" R="$2"; mkdir -p "$d/test"; cp -r "$BASE/rules_flutter/e2e/android_modules/lib" "$d/"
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
load("@rules_flutter//flutter:linux.bzl", "flutter_linux_app")
exports_files(["pubspec.lock"])
flutter_library(name = "lib", package_name = "counter", srcs = glob(["lib/**/*.dart"]), deps = ["@deps//:flutter"])
flutter_application(name = "my_app", package_name = "counter", main = "lib/main.dart", deps = [":lib"])
flutter_test(name = "widget_test", package_name = "counter", main = "test/widget_test.dart", deps = [":lib", "@deps//:flutter", "@deps//:flutter_test"])
flutter_linux_app(name = "my_app_linux", application = ":my_app")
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
  printf 'common --tool_java_language_version=25\ncommon --tool_java_runtime_version=remotejdk_25\ncommon --noshow_progress\ncommon --repo_contents_cache=\ntry-import %%workspace%%/.bazelrc.lab\n' >"$d/.bazelrc"
}
lab_rc() { printf 'startup --output_base=%s\ncommon --repository_cache=%s\n' "$2" "$3" >"$1/.bazelrc.lab"; }
wipe() { [ -d "$1" ] || return 0; chmod -R u+w "$1" 2>/dev/null || true; rm -rf "$1"; }

pre() { python3 -m py_compile "$P" "$S"; qf "$W/fa" "$BASE"; qf "$W/fb" "$HEAD"; grep -n override "$W/fa/MODULE.bazel" "$W/fb/MODULE.bazel"; }

one() { # SIDE N: a first widget test on a fresh machine: empty download cache, new output base. A row: seconds, repositories, MB downloaded, MB in external/
  local v="$1" n="$2" d="$W/f$1" ob="$SCR/fob-$1" rc="$SCR/frc-$1" t0 s rc_=0
  (cd "$d" && bazel shutdown 2>/dev/null) || true; wipe "$ob"; wipe "$rc"; lab_rc "$d" "$ob" "$rc"
  t0=$(date +%s%N)
  (cd "$d" && bazel test //:widget_test --test_output=errors --profile="$OUT/fresh-$v-$n.gz" >"$OUT/fresh-$v-$n.log" 2>&1) || rc_=$?
  s=$(python3 -c "import time;print(f'{time.time()-$t0/1e9:.2f}')")
  [ $rc_ = 0 ] || { tail -60 "$OUT/fresh-$v-$n.log"; bad "fresh $v $n: exit $rc_"; return 0; }
  ls "$ob/external" | grep -v '\.marker$' | sort >"$OUT/fresh-repos-$v-$n.txt"
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$v" "$n" "$s" "$(wc -l <"$OUT/fresh-repos-$v-$n.txt")" "$(du -sm "$rc" | cut -f1)" "$(du -sm "$ob/external" | cut -f1)" | tee -a "$OUT/fresh.tsv"
}
fresh() {
  local i; : >"$OUT/fresh.tsv"
  for i in 1 2 3 4 5; do if [ $((i % 2)) = 1 ]; then one a $i; one b $i; else one b $i; one a $i; fi; done
  python3 "$S" "$OUT/fresh.tsv" | tee -a "$GITHUB_STEP_SUMMARY"
  diff "$OUT/fresh-repos-a-1.txt" "$OUT/fresh-repos-b-1.txt" | grep '^[<>]' | tee -a "$GITHUB_STEP_SUMMARY" || true
  python3 "$P" "$OUT/fresh-a-1.gz" 25 | head -45; python3 "$P" "$OUT/fresh-b-1.gz" 25 | head -45
}
warm() { # the download cache warm (a machine that has built before), a new output base each time
  local v; for v in a b; do lab_rc "$W/f$v" "$SCR/wob-$v" "$SCR/wrc"; (cd "$W/f$v" && full "warm-fill-$v" bazel test //:widget_test); done
  apart "$W/fa" "$W/fb"
  ab --name "first widget test, download cache warm, new output base; A main, B the primary toolchain without the desktop engine, sysroot, release gen_snapshot, product dill" --pairs 5 --warmup 1 \
    --prep-a "cd $W/fa && bazel shutdown && chmod -R u+w $SCR/wob-a && rm -rf $SCR/wob-a" --prep-b "cd $W/fb && bazel shutdown && chmod -R u+w $SCR/wob-b && rm -rf $SCR/wob-b" \
    --a "cd $W/fa && bazel test //:widget_test" --b "cd $W/fb && bazel test //:widget_test"
}
compare() { # the same actions for the test and the Linux app in three modes, from one path; the app builds; the tests
  local v m d="$SCR/same" R; for v in a b; do [ $v = a ] && R="$BASE" || R="$HEAD"
    wipe "$d"; qf "$d" "$R"; lab_rc "$d" "$SCR/sob" "$SCR/wrc"
    for m in fastbuild opt dbg; do (cd "$d" && bazel aquery -c $m --output=text 'mnemonic(".*", deps(//:widget_test) + deps(//:my_app_linux))' 2>"$OUT/aq-$v-$m.log" | sed "s#$R#CHECKOUT#g") >"$SCR/aq-$v-$m" || { tail -30 "$OUT/aq-$v-$m.log"; bad "aquery $v $m"; }; done
    (cd "$d" && full "app-$v" bazel build -c opt //:my_app_linux) || say "release Linux app, $v: does not build (see app-$v.log)"
    grep -E '^ERROR' "$OUT/app-$v.log" | sed "s#$R#CHECKOUT#g" | sort -u >"$SCR/apperr-$v" || true
    (cd "$d" && bazel shutdown); wipe "$SCR/sob"
  done
  for m in fastbuild opt dbg; do say "$m: $(grep -c '^action ' "$SCR/aq-a-$m") actions"; python3 "$HEAD/.optlab/aqcanon.py" "$SCR/aq-a-$m" "$SCR/aq-b-$m" && say "action graph of the widget test and the Linux app, -c $m: the same actions" || bad "action graph of the widget test and the Linux app, -c $m: A and B differ (above)"; done
  same "$SCR/apperr-a" "$SCR/apperr-b" "errors of the release Linux app build (empty: it builds)"
}
units() { tests_ab flutter rules_flutter "//flutter/tests/..." 'toolchain|engine|desktop|linux|aot|product|sysroot|snapshot|repositor'; }
SMOKE_LIMIT=60 smoke pre
# fresh: passed in 49444810946 (5 pairs); warm: no time gain is expected after fresh, and it does not fit in 30 minutes
section compare compare
# units: green in 49450290642 (169 of 169 tests on both sides)
finish
