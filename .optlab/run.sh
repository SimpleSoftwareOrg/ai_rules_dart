#!/usr/bin/env bash
# The staged-directive guard: less work per directive. And what reading the runfiles metadata costs.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
mk_dart "$SCR/w" "$BASE" "$BASE/rules_dart/e2e/build_runner/pubspec.lock"
(cd "$SCR/w" && bazel query 'labels(actual, @h0//:all)' >/dev/null)
O=$(ob "$SCR/w"); SDK=$(ls -d "$O"/external/*dart+dart_linux-x64)
FORMATTED=1 format_head "$SDK"
mkdir -p "$SCR/stage"
for d in "$O"/external/*pub+h0__*; do
  n=${d##*__}; [ -d "$d/lib" ] || continue
  mkdir -p "$SCR/stage/$n"; cp -rL "$d/lib" "$SCR/stage/$n/"
done
say "staged tree: $(find "$SCR/stage" -name '*.dart' | wc -l) Dart files, $(find "$SCR/stage" -name '*.dart' -print0 | xargs -0 cat | wc -lc | xargs) (lines, bytes)"
[ "$(find "$SCR/stage" -name '*.dart' | wc -l)" -gt 1000 ]
cat >"$SCR/bench.dart" <<'E'
import 'dart:io';
import 'GUARD';
void main(List<String> a) {
  final s = Stopwatch()..start();
  final src = readStagedDartSources(a);
  final read = s.elapsedMicroseconds;
  final v = stagedDirectiveViolationsIn(src, a, tool: 't');
  stderr.writeln('${src.length} files, read ${read ~/ 1000} ms, check ${(s.elapsedMicroseconds - read) ~/ 1000} ms');
  v.forEach(print);
}
E
for v in a:"$BASE" b:"$HEAD"; do
  sed "s#GUARD#${v#*:}/rules_dart/dart/guard/lib/directive_guard.dart#" "$SCR/bench.dart" >"$SCR/bench_${v%%:*}.dart"
  "$SDK/bin/dart" compile exe -o "$SCR/guard.${v%%:*}" "$SCR/bench_${v%%:*}.dart" >/dev/null
  for i in 1 2 3; do say "guard ${v%%:*}: $("$SCR/guard.${v%%:*}" "$SCR/stage" 2>&1 >"$SCR/viol.${v%%:*}")"; done
done
same "$SCR/viol.a" "$SCR/viol.b" "$(wc -l <"$SCR/viol.a") diagnostics of the guard"
# Directives that try to leave the tree, 25 in each file: both guards must refuse exactly the same ones.
python3 "$HEAD/.optlab/hostile.py" "$SCR/hostile" 4000; ln -s hostile "$SCR/hostile-link"
for r in hostile hostile-link "hostile/lib hostile/p/lib/" "./hostile//"; do
  for v in a b; do (cd "$SCR" && ./guard.$v $r >"$SCR/hv.$v" 2>"$SCR/hv.$v.err") || { bad "guard $v stops on: $r"; tail -20 "$SCR/hv.$v.err"; }; done
  [ "$(wc -l <"$SCR/hv.a")" -gt 1000 ] || bad "the hostile tree gives too few diagnostics"
  same "$SCR/hv.a" "$SCR/hv.b" "$(wc -l <"$SCR/hv.a") diagnostics for 4000 hostile files, roots: $r"
done
ab --name "guard over the staged tree" --pairs 15 --a "$SCR/guard.a $SCR/stage" --b "$SCR/guard.b $SCR/stage"
(cd "$SCR/w" && bazel shutdown)
tests_ab dart_tests rules_dart '//dart/...' 'guard|runfiles'
