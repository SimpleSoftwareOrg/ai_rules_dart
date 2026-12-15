#!/usr/bin/env bash
# //flutter:share_flavour_modules has the default flag scope, so it reaches the exec configuration: in e2e/linux_example the
# Flutter module compiler (and compile_wrapper, kernel_link, import_check, hook_runner, ...) is registered in 4 exec
# configurations, 2 of them only because a rule sets the flag false by a transition. B: `scope = "target"` on the flag (as
# rules_dart's //dart/private:vm_product). Measures: action and configuration counts (aquery), `bazel test //...` green on
# both, clean `bazel build //...` (bazel clean between, repositories kept) A/B with profiles, and what a command-line flip of
# the flag rebuilds.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
E=rules_flutter/e2e/linux_example
dir() { if [ "$1" = a ]; then echo "$BASE/$E"; else echo "$HEAD/$E"; fi; }
bz() { local s="$1"; shift; local c="$1"; shift; (cd "$(dir "$s")" && bazel --output_base="$SCR/ob-$s" "$c" --repository_cache="$RC" --noshow_progress "$@"); }
export -f dir bz; export E SCR RC OUT

counts() {
  for s in a b; do
    last 2 bz $s build --nobuild //...
    bz $s aquery --output=jsonproto 'deps(//...)' >"$SCR/$s.aq.json" 2>"$OUT/$s.aq.err" || { tail -50 "$OUT/$s.aq.err"; return 1; }
    python3 "$HEAD/.optlab/count.py" "$s" <"$SCR/$s.aq.json" | tee "$OUT/$s.counts.txt"
    bz $s cquery 'deps(//...)' --output=label 2>/dev/null >"$SCR/$s.cq.txt"
    echo "$s: cquery deps(//...): $(wc -l <"$SCR/$s.cq.txt") configured targets, $(grep -o '([0-9a-f]*)' "$SCR/$s.cq.txt" | sort -u | wc -l) configurations"
  done
}
tests_once() { # untimed, every variant once; tests must be green on both
  for s in a b; do
    echo "== $s: bazel test //..."
    bz $s test //... >"$OUT/$s.test.log" 2>&1 || { tail -100 "$OUT/$s.test.log"; echo "FAILED: $s test"; return 1; }
    grep -E "^//|Executed|INFO: Elapsed|processes" "$OUT/$s.test.log" || true
  done
}
timing() {
  mkdir -p "$OUT/prof"
  python3 "$AB" --name linux_example_clean_build --pairs 4 --warmup 0 \
    --prep-a 'bz a clean' --prep-b 'bz b clean' \
    --a 'bz a build //... --profile="$OUT/prof/a-$(date +%s).gz" >/dev/null 2>&1' \
    --b 'bz b build //... --profile="$OUT/prof/b-$(date +%s).gz" >/dev/null 2>&1'
  python3 "$HEAD/.optlab/profsum.py" "$OUT"/prof/a-*.gz "$OUT"/prof/b-*.gz
}
flip() { # after a full build: what does a command-line flip of the flag rebuild?
  for s in a b; do
    bz $s build //... --profile="$OUT/prof/flip-$s.gz" --@rules_flutter//flutter:share_flavour_modules=false >"$OUT/$s.flip.log" 2>&1 || { tail -60 "$OUT/$s.flip.log"; return 1; }
    grep -E "INFO: Elapsed|processes" "$OUT/$s.flip.log" || true
    python3 "$HEAD/.optlab/profsum.py" "$OUT/prof/flip-$s.gz"
    python3 "$HEAD/.optlab/prof.py" "$OUT/prof/flip-$s.gz" 12 | sed -n '/actions,/,/critical/p' || true
  done
}
SMOKE_LIMIT=100 smoke true
export SECTION_LIMIT=1300
section tests tests_once
section counts counts
section timing timing tests
section flip flip timing
finish
