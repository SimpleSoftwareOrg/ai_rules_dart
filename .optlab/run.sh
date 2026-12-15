#!/usr/bin/env bash
# The README's Gazelle snippet puts gazelle_binary + gazelle in the root BUILD without `manual`, so every `bazel build //...` /
# `bazel test //...` of a user compiles rules_go's stdlib twice and links Gazelle (~3 min CPU in e2e/ext_exemplar). Our own
# CI already leaves them out (ext_exemplar/test_targets.txt). Same checkout, same output base, `bazel clean` before each:
# A = `bazel test //...` (what the BUILD file and README say), B = the same without the gazelle targets (= tags manual).
# Then once: what `bazel run //:gazelle` costs from a clean output tree (what a prebuilt binary would save) and that it
# leaves the checked-in BUILD files unchanged.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
W="$BASE/rules_dart/e2e/ext_exemplar"
bz() { local c="$1"; shift; (cd "$W" && bazel --output_base="$SCR/ob" "$c" --repository_cache="$RC" --noshow_progress "$@"); }
export -f bz; export W SCR RC OUT
once() {
  echo "== A untimed: bazel test //..."
  bz test //... >"$OUT/a.test.log" 2>&1 || { tail -100 "$OUT/a.test.log"; return 1; }
  grep -E "^//|Executed|INFO: Elapsed|processes" "$OUT/a.test.log" || true
  echo "== B untimed: bazel test --target_pattern_file=test_targets.txt"
  bz clean
  bz test --target_pattern_file=test_targets.txt >"$OUT/b.test.log" 2>&1 || { tail -100 "$OUT/b.test.log"; return 1; }
  grep -E "^//|Executed|INFO: Elapsed|processes" "$OUT/b.test.log" || true
}
timing() {
  mkdir -p "$OUT/prof"
  python3 "$AB" --name ext_exemplar_clean_test --pairs 4 --warmup 0 --prep-a 'bz clean' --prep-b 'bz clean' \
    --a 'bz test //... --profile="$OUT/prof/a-$(date +%s).gz" >/dev/null 2>&1' \
    --b 'bz test --target_pattern_file=test_targets.txt --profile="$OUT/prof/b-$(date +%s).gz" >/dev/null 2>&1'
  python3 "$HEAD/.optlab/profsum.py" "$OUT"/prof/a-*.gz "$OUT"/prof/b-*.gz
  for f in "$OUT"/prof/a-*.gz; do python3 "$HEAD/.optlab/prof.py" "$f" 12 | sed -n '/actions,/,/categories/p'; break; done
}
run_gazelle() {
  bz clean
  local t=$SECONDS
  bz run //:gazelle --profile="$OUT/prof/gazelle-run.gz" >"$OUT/gazelle-run.log" 2>&1 || { tail -80 "$OUT/gazelle-run.log"; return 1; }
  echo "bazel run //:gazelle after bazel clean: $((SECONDS - t)) s"
  python3 "$HEAD/.optlab/prof.py" "$OUT/prof/gazelle-run.gz" 12 | sed -n '/actions,/,/categories/p'
  t=$SECONDS; bz run //:gazelle >/dev/null 2>&1; echo "again, warm: $((SECONDS - t)) s"
  echo "BUILD files changed by gazelle: $(git -C "$BASE" status --porcelain -- rules_dart/e2e/ext_exemplar | wc -l)"
  git -C "$BASE" status --porcelain -- rules_dart/e2e/ext_exemplar | head -20
}
SMOKE_LIMIT=100 smoke true
export SECTION_LIMIT=1300
section once once
section timing timing once
section gazelle run_gazelle once
finish
