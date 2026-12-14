# E12: the tests of build hooks on its own tree, with the updated expectations.
. "$LAB/lib.sh"; bad=0
t() { local n=$1 d=$2 s=$3 r=0; shift 3; cd "$HEAD/$d"; timeout "$s" $BZ test --keep_going "$@" > "$OUT/e12t.$n.log" 2>&1 || r=$?
  say "- E12 tests $n: exit $r, $(grep -E '^Executed' "$OUT/e12t.$n.log" | tail -1)"; [ $r = 0 ] || { bad=1; grep -E "FAILED|TIMEOUT|^ERROR|Changed " "$OUT/e12t.$n.log" | cut -c1-300 | head -30 || true; }; $BZ shutdown; }
t rules_dart rules_dart 700 //dart/private/tools/hook_runner:all //dart/pub/tests:all
t link_hook rules_dart/e2e/link_hook 400 //...
t rules_flutter rules_flutter 500 //flutter/tests:native_assets_test
exit $bad
