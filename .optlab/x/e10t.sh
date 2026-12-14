# E10: the covering tests of a dart_test without a configuration of its own, on its own tree.
. "$LAB/lib.sh"; cd "$HEAD/rules_dart"; r=0
timeout 900 $BZ test --keep_going //dart/tests:all //dart/tests/link_modules:all > "$OUT/e10t.tests.log" 2>&1 || r=$?
say "- E10 tests: exit $r, $(grep -E '^Executed' "$OUT/e10t.tests.log" | tail -1)"; grep -E "FAILED|TIMEOUT|^ERROR" "$OUT/e10t.tests.log" | cut -c1-300 | head -20 || true; $BZ shutdown; exit $r
