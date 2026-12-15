#!/usr/bin/env bash
# L3 h8: as h4, with gate (no store for requests with few own inputs) and its test adjustments (gatetests) on top. h4:
# the tests that cover p0a (project_layout.dart) and paths (analyzer_summary.dart) on lane 2's stacked tree: every
# analyzer, worker, layout, format and fix test of //dart/private/tools and the analyze tests of //dart/tests, on
# both = all7 + p0a + paths (with the repository's own analyze aspect and format check of what they build); a test that
# fails there runs again on all7 (= without the two) to tell a regression from an old failure.
set -euo pipefail
export SECTION_LIMIT=1500 SMOKE_LIMIT=300
source "$HEAD/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
setup() { arm both asp links s1 p0 fa b1 s3 p0a paths gate gatetests; arm all7 asp links s1 p0 fa b1 s3 p0a paths; git -C "$GITHUB_WORKSPACE/arm-both" diff --stat | tail -3; }
pick_tests() {
  { bazel query --noshow_progress 'filter("analy|worker|layout|summar|session|cache|timing", tests(//dart/private/tools/...) except attr(tags, "manual", tests(//dart/private/tools/...)))' 2>/dev/null
    bazel query --noshow_progress 'filter("analy|layout|summar|format|fix", tests(//dart/tests/...) except attr(tags, "manual", tests(//dart/tests/...)))' 2>/dev/null; } | sort -u
}
tests_both() {
  cd "$GITHUB_WORKSPACE/arm-both/rules_dart"
  pick_tests > "$OUT/tests.list"; say "tests: $(wc -l < "$OUT/tests.list")"
  bazel test --noshow_progress -k --test_output=errors $(cat "$OUT/tests.list") > "$OUT/tests-both.txt" 2>&1 || true
  pick -E '^//.* (PASSED|FAILED|TIMEOUT|NO STATUS|FLAKY|SKIPPED)|^Executed|^ERROR' "$OUT/tests-both.txt" | grep -v PASSED | cut -c1-300 | head -60
  say "both: $(pick -c ' PASSED' "$OUT/tests-both.txt") passed, $(pick -c -E ' (FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-both.txt") failed; $(pick -E '^Executed' "$OUT/tests-both.txt" | tail -1)"
  pick -E '^//.* (FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-both.txt" | awk '{print $1}' > "$OUT/failed.list"
  pick -E '^ERROR' "$OUT/tests-both.txt" | head -20
  bazel shutdown
}
tests_all7() {
  [ -s "$OUT/failed.list" ] || { say "nothing failed on both"; return 0; }
  cd "$GITHUB_WORKSPACE/arm-all7/rules_dart"
  bazel test --noshow_progress -k --test_output=errors $(cat "$OUT/failed.list") > "$OUT/tests-all7.txt" 2>&1 || true
  pick -E '^//.* (PASSED|FAILED|TIMEOUT|NO STATUS)' "$OUT/tests-all7.txt" | cut -c1-200 | tee -a "$GITHUB_STEP_SUMMARY"
  bazel shutdown
}
smoke setup
section tests_both tests_both smoke
section tests_all7 tests_all7 tests_both
finish
