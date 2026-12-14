# All patches together: the import check as a rule outside //dart sees it, in a Bazel of its own.
. "$LAB/lib.sh"; cd "$HEAD/rules_dart"; r=0
timeout 1200 $BZ test //dart/tests/import_check_export:import_check_export_test > "$OUT/nested.tests.log" 2>&1 || r=$?
say "- nested Bazel test, all patches: exit $r, $(grep -E '^Executed|PASSED|FAILED|NO STATUS' "$OUT/nested.tests.log" | tail -2 | tr -s ' ' | tr '\n' ' ')"; $BZ shutdown; exit $r
