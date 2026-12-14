#!/usr/bin/env bash
# What `//flutter:defs.bzl` loads for a user who builds nothing for Apple: rules_apple and rules_swift come in through
# the iOS branch of flutter_integration_test (A). In B an iOS test passes `ios_app = flutter_ios_app`, as Android does.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
app() {
  mkdir -p "$1/app/lib" "$1/app/test"
  cat >"$1/app/BUILD.bazel" <<'EOB'
load("@rules_flutter//flutter:defs.bzl", "flutter_library", "flutter_test")
flutter_library(name = "lib", srcs = ["lib/a.dart"], package_name = "lab", deps = ["@h0//:flutter"])
flutter_test(name = "t", package_name = "lab", size = "medium", main = "test/a_test.dart", deps = [":lib", "@h0//:flutter", "@h0//:flutter_test"])
EOB
  echo "import 'package:flutter/material.dart'; Widget w() => const Text('x', textDirection: TextDirection.ltr);" >"$1/app/lib/a.dart"
  cat >"$1/app/test/a_test.dart" <<'EOB'
import 'package:flutter_test/flutter_test.dart';
import 'package:lab/a.dart';
void main() { testWidgets('t', (t) async { await t.pumpWidget(w()); expect(find.text('x'), findsOneWidget); }); }
EOB
}
LOCK="$BASE/rules_flutter/e2e/android_plugins/pubspec.lock"
for v in a b; do [ $v = a ] && R="$BASE" || R="$HEAD"; mk_flutter "$SCR/$v" "$R" "$LOCK"; app "$SCR/$v"; done
for v in a b; do cd "$SCR/$v"
  bazel build --nobuild //app:t 2>&1 | tail -2
  bazel query 'loadfiles(//app:t)' 2>/dev/null | sort >"$OUT/loads-$v.txt"; bazel query 'loadfiles(deps(//app:t))' 2>/dev/null | sort >"$OUT/loads-deps-$v.txt"
  O=$(ob "$SCR/$v")
  say "$v: //app loads $(wc -l <"$OUT/loads-$v.txt") .bzl files, its whole closure $(wc -l <"$OUT/loads-deps-$v.txt"); $(ls "$O/external" | grep -vc '\.marker$\|^@') repositories fetched, $(du -sm "$O/external" | cut -f1) MB; heap after GC $(bazel info used-heap-size-after-gc 2>/dev/null)"
  sed -E 's#^@@?([^/]*)//.*#\1#' "$OUT/loads-deps-$v.txt" | sort | uniq -c | sort -rn | head -14 | tee -a "$GITHUB_STEP_SUMMARY"
  ls "$O/external" | grep -v '\.marker$' | sort >"$OUT/repos-$v.txt"
done
say "repositories only A fetches: $(comm -23 "$OUT/repos-a.txt" "$OUT/repos-b.txt" | xargs)"
apart "$SCR/a" "$SCR/b"
cd "$SCR"
python3 "$AB" --name "server restart, analyse one flutter_test" --pairs 12 --prep-a "cd $SCR/a && bazel shutdown" --prep-b "cd $SCR/b && bazel shutdown" \
  --a "cd $SCR/a && bazel build --nobuild //app:t" --b "cd $SCR/b && bazel build --nobuild //app:t"
python3 "$AB" --name "first build of a fresh output base, archives cached, analyse one flutter_test" --pairs 5 --warmup 0 \
  --prep-a "cd $SCR/a && bazel clean --expunge" --prep-b "cd $SCR/b && bazel clean --expunge" \
  --a "cd $SCR/a && bazel build --nobuild //app:t" --b "cd $SCR/b && bazel build --nobuild //app:t"
for v in a b; do (cd "$SCR/$v"; bazel shutdown; bazel build --nobuild //app:t --profile="$OUT/restart-$v.profile.gz" >/dev/null 2>&1; bazel test //app:t 2>&1 | tail -3); done | tee -a "$GITHUB_STEP_SUMMARY"
for v in a b; do (cd "$SCR/$v"; bazel shutdown); done
(cd "$HEAD/rules_flutter/e2e/integration_ios" && bazel query --lockfile_mode=off 'kind("flutter_ios_integration_test", //...)' 2>&1 | tail -14) | tee -a "$GITHUB_STEP_SUMMARY"
cd "$HEAD/rules_flutter" && T=$(bazel query --lockfile_mode=off 'filter("integration|plugin|ios", tests(//flutter/tests/...))' 2>/dev/null) && bazel test --lockfile_mode=off --keep_going $T 2>&1 | tail -40 | tee -a "$GITHUB_STEP_SUMMARY"
