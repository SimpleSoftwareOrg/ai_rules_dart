#!/usr/bin/env bash
# D1: drop project_staging.bzl's placement helpers and in-place root parameters that no rule calls (tests only).
# Proof: every action of rules_dart's own targets keeps its key (aquery, before and after the patch), and the tests that
# load project_staging.bzl, dart_web_application, dart_format and analyze_targets pass.
set -euo pipefail
OUT="$GITHUB_WORKSPACE/optlab-out"; mkdir -p "$OUT"
P="$RUNNER_TEMP/pre"; git -C "$HEAD" worktree add --detach "$P" "$(git -C "$HEAD" rev-parse "HEAD^{/^D1: drop}^")" > /dev/null
echo "patch: $(git -C "$HEAD" diff --stat "$(git -C "$HEAD" rev-parse "HEAD^{/^D1: drop}^")" HEAD -- rules_dart | tail -1)" | tee -a "$GITHUB_STEP_SUMMARY"
keys() { (cd "$1/rules_dart" && bazel aquery --output=text '//...' 2>/dev/null) | awk '/^action /{a=$0} /^  Target: /{t=$2} /^  ActionKey: /{print t "\t" a "\t" $2}' | sort > "$2"; }
keys "$P" "$OUT/keys-pre.tsv"; keys "$HEAD" "$OUT/keys-post.tsv"
echo "actions before $(wc -l < "$OUT/keys-pre.tsv"), after $(wc -l < "$OUT/keys-post.tsv"), lines that differ $(diff "$OUT/keys-pre.tsv" "$OUT/keys-post.tsv" | grep -c '^[<>]' || true)" | tee -a "$GITHUB_STEP_SUMMARY"
diff "$OUT/keys-pre.tsv" "$OUT/keys-post.tsv" | head -20 || true
(cd "$P/rules_dart" && bazel shutdown)
cd "$HEAD/rules_dart"
T=$(bazel query 'attr(name, "staging|web|format|analyze_targets|fix", tests(//dart/tests/...)) except attr(tags, "manual", //dart/tests/...)' 2>/dev/null | tr '\n' ' ')
echo "$(echo $T | wc -w) tests" | tee -a "$GITHUB_STEP_SUMMARY"
rc=0; bazel test --keep_going --test_output=errors -- $T > "$OUT/tests.log" 2>&1 || rc=$?
grep -E "^//.*(FAILED|NO STATUS)|Executed" "$OUT/tests.log" | tee -a "$GITHUB_STEP_SUMMARY" || true
[ $rc = 0 ] || tail -n 80 "$OUT/tests.log"
exit $rc
