"""pairs.py ROWS.jsonl [FIELD...]: rows {"pair", "kind", "side" (A|B), "wall", ...}; per edit kind and field: medians, spread, B faster count, sign-test p."""
import json, math, statistics as st, sys, collections
rows = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]
fields = sys.argv[2:] or ["wall"]
by = collections.defaultdict(dict)
for r in rows: by[(r["kind"], r["pair"])][r["side"]] = r
def p_sign(k, n):  # two-sided
    if n == 0: return 1.0
    t = sum(math.comb(n, i) for i in range(0, min(k, n - k) + 1)) / 2 ** n
    return min(1.0, 2 * t)
print("| kind | field | pairs | A median (min..max) | B median (min..max) | B-A median | B faster | p |\n|---|---|---|---|---|---|---|---|")
for kind in sorted({k for k, _ in by}):
    ps = [v for (k, _), v in sorted(by.items()) if k == kind and "A" in v and "B" in v]
    for f in fields:
        a = [p["A"][f] for p in ps]; b = [p["B"][f] for p in ps]; d = [y - x for x, y in zip(a, b)]
        if not a: continue
        k = sum(1 for x in d if x < 0)
        print(f"| {kind} | {f} | {len(ps)} | {st.median(a):.2f} ({min(a):.2f}..{max(a):.2f}) | {st.median(b):.2f} ({min(b):.2f}..{max(b):.2f}) | {st.median(d):+.2f} | {k}/{len(d)} | {p_sign(k, len(d)):.3f} |")
