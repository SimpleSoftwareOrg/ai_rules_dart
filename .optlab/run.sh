#!/usr/bin/env bash
# G8: the covering tests of the v-homeenv cleanup (writable_home_env without its unused `beside` argument, one package:test
# runner template in pub/private/build_content.bzl): Starlark unit tests of common.bzl, the pub tests (pub_scc_test checks the
# generated BUILD text of spokes and merged cycles), then every target of rules_dart's //dart/... built (all 20 callers load),
# then a generated workspace with package:test, a binary and the lint aspect (every action kind that sets HOME).
set -euo pipefail
export SECTION_LIMIT=480 SMOKE_LIMIT=600
. "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
first() { cd "$HEAD/rules_dart"; tests //dart/tests:common_test //dart/tests:pub_scc_test //dart/tests:link_hook_test; }
unit() { cd "$HEAD/rules_dart"; bz test --build_tests_only --keep_going --test_tag_filters=-manual,-requires-network //dart/tests/... //dart/pub/...; grep '^Executed\|FAILED\|NO STATUS' "$LAST" | tee -a "$SUM"; }
alltargets() { cd "$HEAD/rules_dart"; bz build --keep_going //dart/...; }
e2e() {
  gen "$T/w40" "$HEAD" --libraries=40 --lines=10000 --package-test --binary > "$OUT/logs/gen40.log" 2>&1 || { tail -60 "$OUT/logs/gen40.log"; return 1; }
  cd "$T/w40"; bz test //...; grep '^Executed' "$LAST" | tee -a "$SUM"
  bz build //... --aspects=@rules_dart//dart:analyze.bzl%dart_analyze --output_groups=+dart_analyze
}
smoke first
section e2e e2e
section unit unit
section alltargets alltargets
finish
