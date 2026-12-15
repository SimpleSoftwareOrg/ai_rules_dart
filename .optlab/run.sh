#!/usr/bin/env bash
# `--@rules_flutter//flutter:extra_dart_defines` / `--@rules_dart//dart:extra_dart_defines` (dart_defines_flag, default scope)
# reach the exec configuration: switching the defines between builds (an environment switch) moves every tool into a new
# exec configuration, so non-prebuilt tools (from a checkout: the module compiler too) build again, and every Dart tool
# compiles with the user's defines. B = `scope = "target"` on both flags. e2e/linux_example: full build, then two switches.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
bz() { local s="$1"; shift; local c="$1"; shift; local d="$BASE/rules_flutter/e2e/linux_example"; [ "$s" = a ] || d="$HEAD/rules_flutter/e2e/linux_example"
  (cd "$d" && bazel --output_base="$SCR/ob-$s" "$c" --repository_cache="$RC" --noshow_progress "$@"); }
F=--@rules_flutter//flutter:extra_dart_defines
side() { # SIDE
  local s="$1"; mkdir -p "$OUT/prof"
  bz $s build //... >"$OUT/$s.full.log" 2>&1 || { tail -100 "$OUT/$s.full.log"; return 1; }
  echo "== $s full build"; grep -E "INFO: Elapsed|processes" "$OUT/$s.full.log" || true
  for v in one two; do
    bz $s build //... "$F=LAB_ENV=$v" --profile="$OUT/prof/$s-$v.gz" >"$OUT/$s.$v.log" 2>&1 || { tail -80 "$OUT/$s.$v.log"; return 1; }
    echo "== $s: switch to LAB_ENV=$v"; grep -E "INFO: Elapsed|processes" "$OUT/$s.$v.log" || true
    python3 "$HEAD/.optlab/profsum.py" "$OUT/prof/$s-$v.gz"
    python3 "$HEAD/.optlab/prof.py" "$OUT/prof/$s-$v.gz" 8 | sed -n '/actions,/,/longest/p' || true
  done
  bz $s shutdown
}
sa() { side a; }; sb() { side b; }
btest() {
  bz b test //... >"$OUT/b.test.log" 2>&1 || { tail -100 "$OUT/b.test.log"; return 1; }
  grep -E "Executed|INFO: Elapsed" "$OUT/b.test.log" || true
}
SMOKE_LIMIT=100 smoke true
export SECTION_LIMIT=900
section a sa
section b sb
section btest btest b
finish
