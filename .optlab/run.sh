#!/usr/bin/env bash
# e2e/hello_world, three checkouts: a = main; c = main + `scope = "target"` on @rules_dart//dart:closed_outlines (#893's fix for
# the flag the mixed_closed_outlines_identity_test transition sets); p = main + `scope = "target"` instead of "universal" on
# //flutter/settings:plugins_from_model (this branch): flutter_pub_packages' `_no_apple_libraries` sets it inside the exec
# configuration, so every tool of the pub packages is configured in an exec configuration of its own that never builds.
# 1. p: configured targets, configurations and actions; analysis time A/B (10 pairs, --define flip discards the analysis cache).
# 2. c: clean build of //:mixed_closed_outlines_identity_test A/B in alternating pairs while the job has time; the test on both.
set -euo pipefail
JOB0=$(date +%s); export JOB0
. "$GITHUB_WORKSPACE/head/.optlab/lib.sh"
. "$HEAD/.optlab/sections.sh"
E=rules_flutter/e2e/hello_world
CO="$SCR/v-co"
dir() { case "$1" in a) echo "$BASE/$E" ;; c) echo "$CO/$E" ;; p) echo "$HEAD/$E" ;; esac; }
bz() { local s="$1"; shift; local c="$1"; shift; (cd "$(dir "$s")" && bazel --output_base="$SCR/ob-$s" "$c" --repository_cache="$RC" --noshow_progress "$@"); }
export -f dir bz; export E SCR RC OUT CO
TT=//:mixed_closed_outlines_identity_test

mkco() {
  git -C "$HEAD" worktree add --detach "$CO" "$(git -C "$BASE" rev-parse HEAD)" >/dev/null 2>&1
  python3 - "$CO/rules_dart/dart/BUILD.bazel" <<'EOF'
import sys
p = sys.argv[1]; s = open(p).read()
old = '    name = "closed_outlines",\n    build_setting_default = False,\n'
assert s.count(old) == 1, "closed_outlines not found"
open(p, "w").write(s.replace(old, old + '    scope = "target",\n'))
EOF
  git -C "$CO" diff | tee "$OUT/c.patch"
}
counts() { # a and p: what analysis configures
  for s in a p; do
    bz $s build --nobuild //... >"$OUT/$s.nobuild.log" 2>&1 || { tail -100 "$OUT/$s.nobuild.log"; return 1; }
    bz $s build --nobuild //... --define=lab=count >"$OUT/$s.nobuild2.log" 2>&1 || { tail -100 "$OUT/$s.nobuild2.log"; return 1; }
    echo "$s: $(grep -E 'INFO: Analyzed' "$OUT/$s.nobuild2.log")"
    bz $s aquery --output=jsonproto 'deps(//...)' >"$SCR/$s.aq.json" 2>"$OUT/$s.aq.err" || { tail -50 "$OUT/$s.aq.err"; return 1; }
    python3 "$HEAD/.optlab/count.py" "$s" <"$SCR/$s.aq.json" | tee "$OUT/$s.counts.txt"
    bz $s cquery 'deps(//...)' --output=label 2>/dev/null >"$SCR/$s.cq.txt"
    echo "$s: cquery deps(//...): $(wc -l <"$SCR/$s.cq.txt") configured targets, $(grep -o '([0-9a-f]*)' "$SCR/$s.cq.txt" | sort -u | wc -l) configurations"
    grep -o '([0-9a-f]*)' "$SCR/$s.cq.txt" | sort | uniq -c | sort -rn | head -20 >"$OUT/$s.cfgs.txt"
  done
  # what goes: configured targets only in a (label + config mnemonic via cquery --output=label shows hashes only)
  python3 - "$SCR/a.cq.txt" "$SCR/p.cq.txt" <<'EOF'
import sys, re, collections
def load(f):
    c = collections.Counter()
    for l in open(f):
        m = re.match(r"(.*) \(([0-9a-f]+)\)$", l.strip())
        if m: c[m.group(2)] += 1
    return c
a, p = load(sys.argv[1]), load(sys.argv[2])
print("configurations only in a:", {k[:12]: v for k, v in a.items() if k not in p})
print("configurations only in p:", {k[:12]: v for k, v in p.items() if k not in a})
EOF
}
analysis() {
  python3 "$AB" --name hello_world_analysis_plugins_from_model --pairs 10 --warmup 1 \
    --a 'bz a build --nobuild //... --define=lab=$RANDOM$RANDOM >/dev/null 2>&1' \
    --b 'bz p build --nobuild //... --define=lab=$RANDOM$RANDOM >/dev/null 2>&1'
  for s in a p; do (cd "$(dir $s)" && bazel --output_base="$SCR/ob-$s" shutdown); done
}
one() { # SIDE PAIR: clean, then a timed build of the test target
  local s="$1" i="$2" t0 t1
  bz $s clean >/dev/null 2>&1
  t0=$(date +%s.%N); bz $s build $TT --profile="$OUT/prof/$s-$i.gz" >"$OUT/$s-$i.log" 2>&1 || { tail -100 "$OUT/$s-$i.log"; return 1; }
  t1=$(date +%s.%N)
  echo "$i $s $(python3 -c "print(f'{$t1-$t0:.1f}')")" | tee -a "$OUT/samples.txt"
  python3 "$HEAD/.optlab/profsum.py" "$OUT/prof/$s-$i.gz"
}
closed() {
  mkdir -p "$OUT/prof"
  for s in a c; do # every variant once, untimed; the test green on both
    bz $s test $TT >"$OUT/$s.test.log" 2>&1 || { tail -100 "$OUT/$s.test.log"; echo "FAILED: $s test"; return 1; }
    echo "$s: $(grep -E "PASSED|FAILED|Elapsed" "$OUT/$s.test.log" | tr '\n' ' ')"
  done
  bz c aquery --output=jsonproto "deps($TT)" >"$SCR/c.aq.json" 2>/dev/null && python3 "$HEAD/.optlab/count.py" c <"$SCR/c.aq.json" | head -3
  bz a aquery --output=jsonproto "deps($TT)" >"$SCR/a2.aq.json" 2>/dev/null && python3 "$HEAD/.optlab/count.py" a <"$SCR/a2.aq.json" | head -3
  local i=1 p0 last=420 t
  while [ $i -le 6 ]; do
    t=$(date +%s); [ $((t - JOB0 + last * 13 / 10)) -lt 2100 ] || { echo "no time for pair $i"; break; }
    p0=$(date +%s)
    if [ $((i % 2)) = 1 ]; then one a $i; one c $i; else one c $i; one a $i; fi
    last=$(( $(date +%s) - p0 )); i=$((i + 1))
  done
  [ -s "$OUT/samples.txt" ] || return 0
  python3 - "$OUT/samples.txt" <<'EOF'
import sys, statistics as st, math
d = {}
for l in open(sys.argv[1]):
    i, s, w = l.split(); d.setdefault(int(i), {})[s] = float(w)
p = [(v["a"], v["c"]) for k, v in sorted(d.items()) if "a" in v and "c" in v]
dl = [b - a for a, b in p]; win = sum(x < 0 for x in dl); m = len(dl); e = max(win, m - win)
pv = min(1.0, 2 * sum(math.comb(m, j) for j in range(e, m + 1)) / 2 ** m) if m else 1.0
print(f"pairs {m}: A median {st.median([a for a, _ in p]):.1f} s, C median {st.median([b for _, b in p]):.1f} s, "
      f"C-A median {st.median(dl):+.1f} s, C faster in {win}/{m}, sign p {pv:.3f}; A {[a for a, _ in p]} C {[b for _, b in p]}")
EOF
}
SMOKE_LIMIT=100 smoke mkco
export SECTION_LIMIT=900
section counts counts
export SECTION_LIMIT=700
section analysis analysis counts
export SECTION_LIMIT=1700
section closed closed
finish
