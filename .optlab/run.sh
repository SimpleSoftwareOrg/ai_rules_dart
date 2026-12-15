#!/usr/bin/env bash
# For #893: e2e/hello_world with //dart:closed_outlines (and //flutter:share_flavour_modules) scoped to the target (B) against
# main (A). Analysis counts, then one `bazel build //...` per side in its own output base (shared repository cache; A first
# fetches), with a profile: which tools run how often. Then `bazel test //...` on B for the tests.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
bz() { local s="$1"; shift; local c="$1"; shift; local d="$BASE/rules_flutter/e2e/hello_world"; [ "$s" = a ] || d="$HEAD/rules_flutter/e2e/hello_world"
  (cd "$d" && bazel --output_base="$SCR/ob-$s" "$c" --repository_cache="$RC" --noshow_progress "$@"); }
counts() {
  for s in a b; do
    last 2 bz $s build --nobuild //...
    bz $s aquery --output=jsonproto 'deps(//...)' >"$SCR/$s.aq.json" 2>"$OUT/$s.aq.err" || { tail -50 "$OUT/$s.aq.err"; return 1; }
    python3 "$HEAD/.optlab/count.py" "$s" <"$SCR/$s.aq.json" | tee "$OUT/$s.counts.txt"
  done
}
builds() {
  mkdir -p "$OUT/prof"
  for s in a b; do
    bz $s build //... --profile="$OUT/prof/$s.gz" >"$OUT/$s.build.log" 2>&1 || { tail -100 "$OUT/$s.build.log"; return 1; }
    echo "== $s"; grep -E "INFO: Elapsed|processes" "$OUT/$s.build.log" || true
    python3 "$HEAD/.optlab/profsum.py" "$OUT/prof/$s.gz"
  done
}
btest() {
  bz b test //... >"$OUT/b.test.log" 2>&1 || { tail -100 "$OUT/b.test.log"; return 1; }
  grep -E "Executed|INFO: Elapsed|FAILED|NO STATUS" "$OUT/b.test.log" || true
  grep -c "PASSED" "$OUT/b.test.log" || true
}
SMOKE_LIMIT=100 smoke true
export SECTION_LIMIT=900
section counts counts
section builds builds
section btest btest builds
finish
