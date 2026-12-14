#!/usr/bin/env bash
# Bundle 6, bazel coverage: main; E4 the copy tool as AOT; E13 on top of it, where the sources a coverage map only names are unused inputs.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
declare -A SHA=([e4]=2c4d2cf12 [e13]=ea3cfd1a2bed2a5aef5490e0a8ead83453d7642c); declare -A REPO=([main]="$BASE")
for v in e4 e13; do git -C "$HEAD" worktree add --detach "$T/r-$v" "${SHA[$v]}" >/dev/null; REPO[$v]="$T/r-$v"; done
G="--libraries=600 --lines=150000 --package-test"; C="--collect_code_coverage --instrumentation_filter=// //tests:all"
for v in main e4 e13; do arm $v "${REPO[$v]}" $G; done
cd "$GITHUB_WORKSPACE"
bodyedit() {
  need main e4 e13; local v a=()
  for v in main e4 e13; do (cd "$T/$v"; bz build $C); a+=("$v=$(edit "$T/$v") && bazel build $C"); done
  python3 "$HEAD/.optlab/abn.py" e13_coverage_build_body_edit 12 1 "${a[@]}"
  for v in main e4 e13; do bash -c "$(edit "$T/$v")"; (cd "$T/$v"; bz build $C --profile="$OUT/cov_$v.gz"); { echo "coverage build after a body edit, $v"; prof "$OUT/cov_$v.gz"; } | tee -a "$SUM"; done
}
maps() { # workspace, file: every coverage map with its digest
  digests "$2.all" 20 "$1" //tests:t0_test "--collect_code_coverage --instrumentation_filter=//" tests && grep 'coverage_map\.json$' "$2.all" > "$2" && [ "$(wc -l < "$2")" -ge 20 ]
}
same() { # label, file, file
  if cmp -s "$2" "$3"; then echo "$1: $(wc -l < "$2") coverage maps identical"; else echo "$1: COVERAGE MAPS DIFFER"; diff "$2" "$3" | head -6; return 1; fi | tee -a "$SUM"
}
correct() { # after the edits above, and after a source is added, then taken away again: the maps of E13 must follow main's
  need main e13; local v
  for v in main e13; do maps "$T/$v" "$T/m1-$v"; done; same "after body edits" "$T/m1-main" "$T/m1-e13"
  for v in main e13; do
    (cd "$T/$v"; cp l0/p0_0/BUILD.bazel "$T/build-$v"; echo 'int extra() => 1;' > l0/p0_0/lib/extra.dart
     sed -i 's#srcs = \["lib/x.dart"\]#srcs = ["lib/extra.dart", "lib/x.dart"]#' l0/p0_0/BUILD.bazel; grep -q extra.dart l0/p0_0/BUILD.bazel; bz build $C)
    maps "$T/$v" "$T/m2-$v"
  done
  same "a source added" "$T/m2-main" "$T/m2-e13"
  if cmp -s "$T/m1-e13" "$T/m2-e13"; then echo "the maps of E13 did not follow the added source"; return 1; fi
  echo "the maps of E13 changed with the added source" | tee -a "$SUM"
  for v in main e13; do (cd "$T/$v"; cp "$T/build-$v" l0/p0_0/BUILD.bazel; bz build $C); maps "$T/$v" "$T/m3-$v"; done
  same "the source taken away" "$T/m3-main" "$T/m3-e13"; cmp "$T/m1-e13" "$T/m3-e13"
}
report() { # bazel coverage itself: the same LCOV from both
  need main e13; local v; cp "$T/main/l0/p0_0/lib/x.dart" "$T/e13/l0/p0_0/lib/x.dart"
  for v in main e13; do (cd "$T/$v"; bz coverage --instrumentation_filter=// --combined_report=lcov //tests:all; cp "$(bazel info output_path 2>/dev/null)/_coverage/_coverage_report.dat" "$T/lcov-$v"); done
  [ "$(grep -c '^SF:' "$T/lcov-main")" -ge 100 ]; cmp "$T/lcov-main" "$T/lcov-e13"; echo "LCOV reports identical, $(grep -c '^SF:' "$T/lcov-main") files" | tee -a "$SUM"
}
checks() { cd "$T/r-e13/rules_dart"
  local more; more=$(bazel query 'filter("coverage|source_set|copy_tree|dart_format_direct|srcs_dir", tests(//dart/tests/... + //dart/private/tools/...)) except attr(tags, manual, //dart/tests/... + //dart/private/tools/...)' 2>"$OUT/logs/query.log") || { tail -100 "$OUT/logs/query.log"; return 1; }
  tests $more
}
section "E13: coverage build after a body edit" bodyedit
section "E13: maps follow the sources" correct
section "E13: coverage report against main" report
for v in main e4 e13; do (cd "$T/$v" && bazel shutdown) || true; done
section "E13: tests" checks
sections
