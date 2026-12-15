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
export -f bz; export W SCR RC OUT HEAD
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
  # build, not test: the tests are the same on both sides and ran green above; the Go part is the same in build and test
  python3 "$AB" --name ext_exemplar_clean_build --pairs 3 --warmup 0 --prep-a 'bz clean' --prep-b 'bz clean' \
    --a 'bz build //... --profile="$OUT/prof/a-$(date +%s).gz" >"$OUT/a.build.log" 2>&1' \
    --b 'bz build --target_pattern_file=test_targets.txt --profile="$OUT/prof/b-$(date +%s).gz" >"$OUT/b.build.log" 2>&1'
  python3 "$HEAD/.optlab/profsum.py" "$OUT"/prof/a-*.gz "$OUT"/prof/b-*.gz
  for f in "$OUT"/prof/a-*.gz; do python3 "$HEAD/.optlab/prof.py" "$f" 12 | sed -n '/actions,/,/categories/p' || true; break; done
}
run_gazelle() {
  mkdir -p "$OUT/prof"; bz clean
  local t=$SECONDS
  bz run //:gazelle --profile="$OUT/prof/gazelle-run.gz" >"$OUT/gazelle-run.log" 2>&1 || { tail -80 "$OUT/gazelle-run.log"; git -C "$BASE" checkout -- rules_dart/e2e/ext_exemplar; return 1; }
  echo "bazel run //:gazelle after bazel clean: $((SECONDS - t)) s"
  t=$SECONDS; bz run //:gazelle >/dev/null 2>&1 || true; echo "again, warm: $((SECONDS - t)) s"
  echo "files changed by gazelle: $(git -C "$BASE" status --porcelain -- rules_dart/e2e/ext_exemplar | wc -l)"
  git -C "$BASE" status --porcelain -- rules_dart/e2e/ext_exemplar | head -20 || true
  git -C "$BASE" diff --stat -- rules_dart/e2e/ext_exemplar | tail -3 || true
  git -C "$BASE" checkout -- rules_dart/e2e/ext_exemplar  # the timing below builds the checked-in files
  git -C "$BASE" clean -fdq -- rules_dart/e2e/ext_exemplar || true
  python3 "$HEAD/.optlab/prof.py" "$OUT/prof/gazelle-run.gz" 12 | sed -n '/actions,/,/categories/p' || true
}
SMOKE_LIMIT=100 smoke true
export SECTION_LIMIT=1000
section once once
section gazelle run_gazelle once
section timing timing once
finish
