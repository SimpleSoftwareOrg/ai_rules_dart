# The covering tests of every patch of this lane, all patches applied together.
. "$LAB/lib.sh"; bad=0
t() { # t NAME DIR TIMEOUT TARGETS...: runs the tests of one workspace
  local n=$1 d=$2 s=$3; shift 3; cd "$HEAD/$d"; local r=0; timeout "$s" $BZ test --keep_going "$@" > "$OUT/tests.$n.log" 2>&1 || r=$?
  say "- tests $n: exit $r, $(grep -E '^Executed' "$OUT/tests.$n.log" | tail -1)"; [ $r = 0 ] || { bad=1; grep -E "FAILED|TIMEOUT|^ERROR" "$OUT/tests.$n.log" | cut -c1-300 | head -30 | tee -a "$GITHUB_STEP_SUMMARY" || true; tail -n 100 "$OUT/tests.$n.log"; }; $BZ shutdown; }
t rules_dart rules_dart 1000 -- //dart/tests:all //dart/tests/link_modules:all //dart/private/tools:import_check_test //dart/private/tools:link_check_test //dart/private/tools/hook_runner:all //dart/pub/tests:all -//dart/tests/import_check_export:import_check_export_test
cd "$HEAD/rules_dart/e2e/layering_check"
for x in user conditional; do if $BZ build //:$x > "$OUT/lay.$x.log" 2>&1; then say "- layering $x built, WRONG"; bad=1; else c=$(grep -c "package 'leaf' is not a direct dependency of //:$x" "$OUT/lay.$x.log" || true); say "- layering $x refused, $c expected messages"; [ "$c" -gt 0 ] || { bad=1; tail -n 40 "$OUT/lay.$x.log"; }; fi; done
$BZ build --features=-dart_layering_check //:user > "$OUT/lay.off.log" 2>&1 && say "- layering off: ok" || { say "- layering off: FAILED"; bad=1; tail -n 40 "$OUT/lay.off.log"; }
$BZ build //:user_ok //:facade_user //:conditional_ok > "$OUT/lay.ok.log" 2>&1 && say "- layering direct and facade: ok" || { say "- layering direct and facade: FAILED"; bad=1; tail -n 40 "$OUT/lay.ok.log"; }; $BZ shutdown
t build_hooks rules_dart/e2e/build_hooks 500 //...
t link_hook rules_dart/e2e/link_hook 500 //...
t rules_flutter rules_flutter 900 //flutter/tests:scc_module_test //flutter/tests:kernel_target_modular_test //flutter/tests:native_assets_test //flutter/tests:validation_test //flutter/tests:flutter_pub_scc_test //flutter/tests:unused_inputs_test //flutter/tests:registrant_twin_test
# Starts a Bazel of its own, which hung once (run 49361718981): last, and with a limit of its own.
t nested_bazel rules_dart 420 //dart/tests/import_check_export:import_check_export_test
exit $bad
