# The ruleset's own tests with every prototype together; a red one is run again on main.
cd "$HEAD/rules_flutter"; rc=0
for s in BASE HEAD; do cd "${!s}/rules_flutter"; echo "$s: rules_flutter/flutter $(find flutter -type f | wc -l) files, $(find flutter -type f -print0 | xargs -0 cat | wc -c) bytes; zip_reader.dart $(wc -l < flutter/private/tools/zip_reader.dart) lines" | sum; done
bazel test --build_tests_only -k //flutter/... >/tmp/t.log 2>&1 || rc=$?
grep -E "^ERROR|^//.*(FAILED|TIMEOUT|NO STATUS)|^Executed" /tmp/t.log | cut -c1-300 | sum
[ $rc != 0 ] || exit 0
R=$(grep -oE "^//[^ ]+ +(FAILED|TIMEOUT|NO STATUS)" /tmp/t.log | awk '{print $1}' | head -20); grep -A25 "^ERROR" /tmp/t.log | head -80
for x in $(grep -oE "[^ ]*testlogs[^ ]*test.log" /tmp/t.log | sort -u | head -6); do echo "--- $x"; tail -40 "$x"; done
cd "$BASE/rules_flutter"; echo "the red ones on main:" | sum; bazel test -k $R 2>&1 | grep -E "^//|^Executed|^ERROR" | cut -c1-200 | sum || true
exit $rc
