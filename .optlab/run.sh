#!/usr/bin/env bash
# Second run for the Gazelle targets of e2e/ext_exemplar. B = the checked-in BUILD with `tags = ["manual"]` on gazelle_binary and
# gazelle (this branch, $HEAD): `bazel test //...` is green and builds no Go, `bazel run //:gazelle` still works. Then 2 more
# pairs of the clean-build timing of the first run: A = main's `bazel build //...`, B = this branch's `bazel build //...`.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
bz() { local s="$1"; shift; local c="$1"; shift; local d="$BASE/rules_dart/e2e/ext_exemplar"; [ "$s" = a ] || d="$HEAD/rules_dart/e2e/ext_exemplar"
  (cd "$d" && bazel --output_base="$SCR/ob-$s" "$c" --repository_cache="$RC" --noshow_progress "$@"); }
export -f bz; export SCR RC OUT HEAD BASE
bside() {
  mkdir -p "$OUT/prof"
  bz b test //... --profile="$OUT/prof/b-test.gz" >"$OUT/b.test.log" 2>&1 || { tail -100 "$OUT/b.test.log"; return 1; }
  grep -E "^//|Executed|INFO: Elapsed|processes" "$OUT/b.test.log" || true
  python3 "$HEAD/.optlab/prof.py" "$OUT/prof/b-test.gz" 10 | sed -n '/actions,/,/critical path/p' || true
  echo "Go actions in B's bazel test //...: $(python3 "$HEAD/.optlab/prof.py" "$OUT/prof/b-test.gz" 100 | grep -c ' Go' || true)"
  local t=$SECONDS
  bz b run //:gazelle -- --mode=diff >"$OUT/b.gazelle.log" 2>&1 || true   # diff mode exits 1 when it would change files
  echo "bazel run //:gazelle -- --mode=diff (tagged manual): $((SECONDS - t)) s"; grep -E "INFO: Elapsed|Running command|ERROR" "$OUT/b.gazelle.log" | head -5 || true
  grep -q "Running command line: bazel-bin/gazelle" "$OUT/b.gazelle.log"
  bz b shutdown
}
aside() { # A untimed once (fetch), so the timing below starts equal
  bz a build //... >"$OUT/a.build0.log" 2>&1 || { tail -100 "$OUT/a.build0.log"; return 1; }
  grep -E "INFO: Elapsed|processes" "$OUT/a.build0.log" || true
}
timing() {
  python3 "$AB" --name ext_exemplar_clean_build_manual --pairs 2 --warmup 0 --prep-a 'bz a clean' --prep-b 'bz b clean' \
    --a 'bz a build //... --profile="$OUT/prof/a-$(date +%s).gz" >"$OUT/a.build.log" 2>&1' \
    --b 'bz b build //... --profile="$OUT/prof/b-$(date +%s).gz" >"$OUT/b.build.log" 2>&1'
  python3 "$HEAD/.optlab/profsum.py" "$OUT"/prof/a-1*.gz "$OUT"/prof/b-1*.gz
}
SMOKE_LIMIT=100 smoke true
export SECTION_LIMIT=1100
section bside bside
section aside aside
section timing timing bside aside
finish
