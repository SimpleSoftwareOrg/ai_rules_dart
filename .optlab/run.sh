#!/usr/bin/env bash
# #893, more pairs: e2e/linux_example clean `bazel build //...` (bazel clean between, repositories kept) on main (A) against
# `scope = "target"` on //flutter:share_flavour_modules (B). Same base commit and B as flavour-exec (3 pairs there).
# Each side builds once untimed first; then alternating pairs, every sample printed as it comes, with a profile.
set -euo pipefail
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
E=rules_flutter/e2e/linux_example
dir() { if [ "$1" = a ]; then echo "$BASE/$E"; else echo "$HEAD/$E"; fi; }
bz() { local s="$1"; shift; local c="$1"; shift; (cd "$(dir "$s")" && bazel --output_base="$SCR/ob-$s" "$c" --repository_cache="$RC" --noshow_progress "$@"); }
export -f dir bz; export E SCR RC OUT

warm() { # every variant once, untimed
  for s in a b; do
    echo "== $s: untimed bazel build //..."
    bz $s build //... >"$OUT/$s.warm.log" 2>&1 || { tail -100 "$OUT/$s.warm.log"; echo "FAILED: $s warm build"; return 1; }
    grep -E "INFO: Elapsed|processes" "$OUT/$s.warm.log" || true
  done
}
one() { # SIDE PAIR: clean, then a timed build; one line per sample
  local s="$1" i="$2" t0 t1
  bz $s clean >/dev/null 2>&1
  t0=$(date +%s.%N)
  bz $s build //... --profile="$OUT/prof/$s-$i.gz" >"$OUT/$s-$i.log" 2>&1 || { tail -100 "$OUT/$s-$i.log"; return 1; }
  t1=$(date +%s.%N)
  echo "$i $s $(python3 -c "print(f'{$t1-$t0:.1f}')")" | tee -a "$OUT/samples.txt"
  python3 "$HEAD/.optlab/profsum.py" "$OUT/prof/$s-$i.gz"
}
pairs() {
  mkdir -p "$OUT/prof"
  for i in 1 2 3; do
    if [ $((i % 2)) = 1 ]; then one a $i; one b $i; else one b $i; one a $i; fi
  done
  python3 - "$OUT/samples.txt" <<'EOF'
import sys, statistics as st, math
d = {}
for l in open(sys.argv[1]):
    i, s, w = l.split(); d.setdefault(int(i), {})[s] = float(w)
p = [(v["a"], v["b"]) for k, v in sorted(d.items()) if "a" in v and "b" in v]
dl = [b - a for a, b in p]; win = sum(x < 0 for x in dl); m = len(dl); e = max(win, m - win)
pv = min(1.0, 2 * sum(math.comb(m, j) for j in range(e, m + 1)) / 2 ** m) if m else 1.0
print(f"pairs {m}: A median {st.median([a for a, _ in p]):.1f} s, B median {st.median([b for _, b in p]):.1f} s, "
      f"B-A median {st.median(dl):+.1f} s, B faster in {win}/{m}, sign p {pv:.3f}; A {[a for a, _ in p]} B {[b for _, b in p]}")
EOF
}
SMOKE_LIMIT=100 smoke true
export SECTION_LIMIT=700
section warm warm
export SECTION_LIMIT=1400
section pairs pairs warm
finish
