"""Summary of fresh.tsv (side, pair, seconds, repositories, MB downloaded, MB external): medians per side and the sign test of the pairs."""
import math, statistics as st, sys
rows = [l.split("\t") for l in open(sys.argv[1]) if l.strip()]
by = {}
for v, n, *x in rows: by.setdefault(v, {})[n] = [float(y) for y in x]
names = ["seconds", "repositories", "MB downloaded", "MB in external/"]
print("| fresh machine, first widget test | A main | B | pairs B lower | sign p |\n|---|---|---|---|---|")
pairs = sorted(set(by.get("a", {})) & set(by.get("b", {})))
for k, nm in enumerate(names):
    a = [by["a"][p][k] for p in pairs]; b = [by["b"][p][k] for p in pairs]
    if not a: break
    w = sum(1 for x, y in zip(a, b) if y < x); l = sum(1 for x, y in zip(a, b) if y > x); m = w + l
    p = min(1.0, 2 * sum(math.comb(m, i) for i in range(0, min(w, l) + 1)) / 2 ** m) if m else 1.0
    print(f"| {nm} (median of {len(a)}) | {st.median(a):.2f} | {st.median(b):.2f} | {w}/{len(a)} | {p:.3f} |")
print("raw: " + "; ".join(f"{p}: A {by['a'][p][0]:.1f} s B {by['b'][p][0]:.1f} s" for p in pairs))
