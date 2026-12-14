# E4: the covering tests of the in-memory package config, on its own tree.
. "$LAB/lib.sh"; cd "$HEAD/rules_dart"; r=0
timeout 900 $BZ test --keep_going //dart/private/tools:package_config_test //dart/private/tools:module_compiler_test //dart/tests:all > "$OUT/e4t.tests.log" 2>&1 || r=$?
say "- E4 tests: exit $r, $(grep -E '^Executed' "$OUT/e4t.tests.log" | tail -1)"; grep -E "FAILED|TIMEOUT|^ERROR" "$OUT/e4t.tests.log" | cut -c1-300 | head -20 || true; $BZ shutdown; exit $r
