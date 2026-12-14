#!/usr/bin/env bash
# Bundle 9, E13 (a coverage map's sources are unused inputs): what bundle 6 had no time for: the tests, and the LCOV of
# `bazel coverage` against main's, on a first run and after an edit that moves lines.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
G="--libraries=24 --lines=3000 --package-test"
arm main "$BASE" $G; arm e13 "$HEAD" $G
cd "$GITHUB_WORKSPACE"
lcov() { # workspace, file: coverage of every test, then their LCOV files as one
  (cd "$T/$1"; bz coverage --instrumentation_filter=// --test_timeout=200 --test_output=errors //tests:all) || return 1
  local root; root=$(cd "$T/$1" && bazel info output_path 2>/dev/null)
  find "$root"/*/testlogs/tests/ -name coverage.dat -size +0 | sed 's#.*/testlogs/##' | sort > "$2.names"
  (cd "$(dirname "$(find "$root" -maxdepth 4 -type d -path '*/testlogs/tests' | sed -n 1p)")" && xargs cat < "$2.names") > "$2"
  echo "$1: $(wc -l < "$2.names") reports, $(grep -c '^SF:' "$2") file records" | tee -a "$SUM"; [ "$(grep -c '^SF:' "$2")" -ge 40 ]
}
report() {
  need main e13; local v r
  for r in first edited; do
    if [ $r = edited ]; then for v in main e13; do (cd "$T/$v"; sed -i '1i // a line more\n// and another' l0/p0_0/lib/x.dart); done; fi
    for v in main e13; do lcov $v "$T/lcov-$r-$v"; done
    cmp "$T/lcov-$r-main" "$T/lcov-$r-e13"; echo "LCOV of the $r run identical" | tee -a "$SUM"
  done
  if cmp -s "$T/lcov-first-e13" "$T/lcov-edited-e13"; then echo "the report did not follow the edit"; return 1; fi
  echo "the report follows the edit" | tee -a "$SUM"
}
checks() {
  cd "$HEAD/rules_dart"; local more
  more=$(bazel query 'filter("coverage|source_set|copy_tree|dart_format_direct|srcs_dir", tests(//dart/tests/... + //dart/private/tools/...)) except attr(tags, manual, //dart/tests/... + //dart/private/tools/...)' 2>"$OUT/logs/query.log") || { tail -100 "$OUT/logs/query.log"; return 1; }
  tests $more
}
section "E13: coverage report against main" report
for v in main e13; do (cd "$T/$v" && bazel shutdown) || true; done
section "E13: tests" checks
sections
