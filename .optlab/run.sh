#!/usr/bin/env bash
# Gazelle's directive parser and the staged-directive guard: less work per line and per directive.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
mk_dart "$SCR/w" "$BASE" "$BASE/rules_dart/e2e/build_runner/pubspec.lock"
(cd "$SCR/w" && bazel query 'labels(actual, @h0//:all)' >/dev/null)
O=$(ob "$SCR/w"); SDK=$(ls -d "$O"/external/*dart+dart_linux-x64)
for v in ga gb stage; do mkdir -p "$SCR/$v"; done
for d in "$O"/external/*pub+h0__*; do
  n=${d##*__}; [ -d "$d/lib" ] || continue
  for v in ga gb; do mkdir -p "$SCR/$v/packages/$n"; cp -rL "$d/lib" "$SCR/$v/packages/$n/"; chmod -R u+w "$SCR/$v/packages/$n"; printf 'name: %s\nenvironment:\n  sdk: ^3.10.0\n' "$n" >"$SCR/$v/packages/$n/pubspec.yaml"; done
  mkdir -p "$SCR/stage/$n"; cp -rL "$d/lib" "$SCR/stage/$n/"
done
find "$SCR/ga" -name 'BUILD*' -delete; find "$SCR/gb" -name 'BUILD*' -delete
say "source tree: $(find "$SCR/ga" -name '*.dart' | wc -l) Dart files, $(find "$SCR/ga" -name '*.dart' -print0 | xargs -0 cat | wc -lc | xargs) (lines, bytes), $(find "$SCR/ga" -type d | wc -l) directories"
for v in a:"$BASE" b:"$HEAD"; do
  (cd "${v#*:}/rules_dart/e2e/gazelle" && bazel build --lockfile_mode=off //:gazelle_bin 2>&1 | tail -3 && cp -L "$(bazel cquery --lockfile_mode=off --output=files //:gazelle_bin 2>/dev/null | head -1)" "$SCR/gz.${v%%:*}")
  : >"$SCR/g${v%%:*}/MODULE.bazel"; printf '# gazelle:dart_build_runner off\n' >"$SCR/g${v%%:*}/BUILD.bazel"
  (cd "$SCR/g${v%%:*}" && "$SCR/gz.${v%%:*}" update -repo_root "$SCR/g${v%%:*}" 2>&1 | tail -3)
done
diff -r "$SCR/ga" "$SCR/gb" && say "Gazelle wrote identical trees: $(find "$SCR/ga" -name BUILD.bazel | wc -l) BUILD files, $(cat $(find "$SCR/ga" -name BUILD.bazel) | wc -l) lines"
python3 "$AB" --name "gazelle update, nothing to change" --pairs 12 --a "cd $SCR/ga && $SCR/gz.a update -repo_root $SCR/ga" --b "cd $SCR/gb && $SCR/gz.b update -repo_root $SCR/gb"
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
cmp "$SCR/viol.a" "$SCR/viol.b" && say "guard: the same $(wc -l <"$SCR/viol.a") diagnostics"
python3 "$AB" --name "guard over the staged tree" --pairs 15 --a "$SCR/guard.a $SCR/stage" --b "$SCR/guard.b $SCR/stage"
# How large the runfiles metadata of a test with many packages is.
mkdir -p "$SCR/w/t"; cat >"$SCR/w/t/BUILD.bazel" <<'E'
load("@rules_dart//dart:defs.bzl", "dart_test")
dart_test(name = "t", size = "small", main = "t.dart", deps = ["@h0//:" + n for n in ["test", "analyzer", "drift", "riverpod", "dio", "retrofit", "freezed_annotation", "injectable", "shelf_static", "mockito", "built_value"]])
E
echo "import 'package:test/test.dart'; void main() => test('t', () {});" >"$SCR/w/t/t.dart"
(cd "$SCR/w" && bazel test //t 2>&1 | tail -3; M=bazel-bin/t/t; ls bazel-bin/t | head -30; wc -lc $M*.repo_mapping $M*.runfiles_manifest $M*.runfiles/MANIFEST 2>/dev/null || true) | tee -a "$GITHUB_STEP_SUMMARY"
grep -c '\*' "$SCR"/w/bazel-bin/t/t*repo_mapping || true
cat >"$SCR/rf.dart" <<E
import 'dart:io';
import '$BASE/rules_dart/dart/runfiles/lib/runfiles.dart';
void main() {
  for (var i = 0; i < 5; i++) {
    final s = Stopwatch()..start();
    final r = Runfiles.create();
    r.tryRlocation('_main/t/t.dart');
    stdout.write(' \${s.elapsedMicroseconds} us');
  }
}
E
"$SDK/bin/dart" compile exe -o "$SCR/rf" "$SCR/rf.dart" >/dev/null
RD=$(ls -d "$SCR"/w/bazel-bin/t/t*.runfiles | head -1)
for i in 1 2 3; do say "Runfiles.create() with the runfiles of that test, five times in one process: $(RUNFILES_DIR="$RD" "$SCR/rf")"; done
cd "$HEAD/rules_dart" && bazel test --lockfile_mode=off //gazelle/... //dart/private/tools:directive_guard_test --keep_going 2>&1 | tail -12 | tee -a "$GITHUB_STEP_SUMMARY"
cd "$HEAD/rules_dart/e2e/gazelle" && bazel test --lockfile_mode=off //:gazelle_test 2>&1 | tail -6 | tee -a "$GITHUB_STEP_SUMMARY"
