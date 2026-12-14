#!/usr/bin/env bash
# Bundle 6, bazel coverage: main; E4 the copy tool as AOT; E13 on top of it, where the sources a coverage map only names are unused inputs.
# Then E12: an entry's kernel written from its own libraries.
set -euo pipefail
. "$HEAD/.optlab/lib.sh"
declare -A SHA=([e4]=2c4d2cf12 [e13]=ea3cfd1a2bed2a5aef5490e0a8ead83453d7642c [e12]=8d384ba22db1ae3e696fbe55cd2a86b4327d565e); declare -A REPO=([main]="$BASE")
DEF=--@rules_dart//dart:extra_dart_defines
for v in e4 e13 e12; do git -C "$HEAD" worktree add --detach "$T/r-$v" "${SHA[$v]}" >/dev/null; REPO[$v]="$T/r-$v"; done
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
ph() { for v in "$@"; do { echo "### phases of $v, every request since the start"; echo '```'; phases "$(cd "$T/$v"; bazel info output_base 2>/dev/null)" | grep -A3 module_compiler; echo '```'; } | tee -a "$SUM"; done; }
cat > "$T/tag.py" <<'PY'
import glob, sys, time
files = sorted(glob.glob(sys.argv[1] + "/tests/test/t*_test.dart"))
assert len(files) >= 10, files
for f in files:
    s = [l for l in open(f).read().split("\n") if not l.startswith("// tag ")]
    if len(sys.argv) < 3: s.insert(0, "// tag %d" % time.time_ns())
    open(f, "w").write("\n".join(s))
PY
entry() { # a changed first line in each of the 20 tests: 20 entry compiles with every library loaded, and their links
  need main e12
  x() { echo "cd $T/$1 && python3 $T/tag.py $T/$1 && bazel build //tests:all ${timing_flags[*]}"; }
  python3 "$HEAD/.optlab/abn.py" e12_twenty_entries 12 1 "main=$(x main)" "e12=$(x e12)"
  ph main e12
  python3 "$T/tag.py" "$T/main" clean; python3 "$T/tag.py" "$T/e12" clean
}
compare() { # variants: every file of the generated packages against main's
  # `set -e` is off where this is called with `||`: every step says what its failure means.
  need main && (cd "$T/main" && bz build //tests:all $DEF=N=7) && digests "$T/sums-main" 2000 "$T/main" //tests:t0_test "$DEF=N=7" . || return 1
  grep -E '  \./(l[0-9]+|tests)/' "$T/sums-main" > "$T/x"; [ "$(wc -l < "$T/x")" -ge 2000 ] || { echo "only $(wc -l < "$T/x") files of main"; return 1; }
  local v bad=0
  for v in "$@"; do
    if ! (need "$v" && cd "$T/$v" && bz build //tests:all $DEF=N=7 && digests "$T/sums-$v" 2000 "$T/$v" //tests:t0_test "$DEF=N=7" .); then echo "$v: outputs not compared, see the log" | tee -a "$SUM"; bad=1; continue; fi
    grep -E '  \./(l[0-9]+|tests)/' "$T/sums-$v" > "$T/y"
    if cmp -s "$T/x" "$T/y"; then echo "$v: outputs identical to main's, $(wc -l < "$T/x") files" | tee -a "$SUM"; else echo "$v: OUTPUTS DIFFER, $(diff "$T/x" "$T/y" | grep -c '^>') files" | tee -a "$SUM"; diff "$T/x" "$T/y" | head -8 || true; bad=1; fi
  done
  return $bad
}
entryout() { compare e12; }

checks12() { cd "$T/r-e12/rules_dart"; local p=//dart/private/tools; tests $p:module_compiler_test $p:module_closure_test $p:kernel_link_test //dart/tests:kernel_test //dart/tests/link_modules:all; }
section "E13: coverage build after a body edit" bodyedit
section "E13: maps follow the sources" correct
section "E13: coverage report against main" report
for v in e4 e13; do (cd "$T/$v" && bazel shutdown) || true; done
arm e12 "${REPO[e12]}" $G; cp "$T/main/l0/p0_0/lib/x.dart" "$T/e12/l0/p0_0/lib/x.dart"; (cd "$T/main"; bz build //tests:all "${timing_flags[@]}"); cd "$GITHUB_WORKSPACE"
section "E12: twenty entry compiles" entry
section "E12: outputs against main" entryout
for v in main e12; do (cd "$T/$v" && bazel shutdown) || true; done
section "E13: tests" checks
(cd "$T/r-e13/rules_dart" && bazel shutdown) || true
section "E12: tests" checks12
sections
