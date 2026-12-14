"""pprof_top.py FILE N [PATTERN]: self and cumulative Starlark CPU time by function and by file, from --starlark_cpu_profile."""
import collections, gzip, sys
d = gzip.open(sys.argv[1]).read(); n = int(sys.argv[2]); pat = sys.argv[3] if len(sys.argv) > 3 else ""
def varint(b, i):
    r = s = 0
    while True:
        c = b[i]; i += 1; r |= (c & 127) << s; s += 7
        if c < 128: return r, i
def fields(b):
    i = 0
    while i < len(b):
        k, i = varint(b, i); t = k & 7
        if t == 0: v, i = varint(b, i)
        elif t == 2: l, i = varint(b, i); v = b[i:i + l]; i += l
        elif t == 1: v = b[i:i + 8]; i += 8
        else: v = b[i:i + 4]; i += 4
        yield k >> 3, v
def ints(v):
    if isinstance(v, int): return [v]
    r, i = [], 0
    while i < len(v): x, i = varint(v, i); r.append(x)
    return r
S, L, F, X = [], {}, {}, []
for f, v in fields(d):
    if f == 6: S.append(v.decode("utf-8", "replace"))
    elif f == 2:
        ids, vals = [], []
        for a, b in fields(v): (ids if a == 1 else vals if a == 2 else []).extend(ints(b) if a in (1, 2) else [])
        X.append((ids, vals))
    elif f == 4:
        i, fs = 0, []
        for a, b in fields(v):
            if a == 1: i = b
            elif a == 4: fs += [y for x, y in fields(b) if x == 1]
        L[i] = fs
    elif f == 5: g = dict(fields(v)); F[g.get(1, 0)] = (g.get(2, 0), g.get(4, 0))
def name(fid): a, b = F[fid]; p = S[b]; return S[a], "/".join(p.split("/")[-4:]), p
self_, cum, file_, filecum, tot = [collections.Counter() for _ in range(4)] + [0]
for ids, vals in X:
    v = vals[-1]; tot += v; st = [name(f) for l in ids for f in L.get(l, [])]
    if not st: continue
    self_[st[0][:2]] += v; file_[st[0][1]] += v
    for k in {s[:2] for s in st}: cum[k] += v
    for k in {s[1] for s in st}: filecum[k] += v
ms = lambda v: "%8.1f ms %5.1f%%" % (v / 1000, 100 * v / max(tot, 1))
print("total Starlark CPU %.0f ms" % (tot / 1000))
for t, c in (("self, by function", self_), ("cumulative, by function", cum), ("self, by file", file_), ("cumulative, by file", filecum)):
    print("--", t)
    for k, v in [x for x in c.most_common() if pat in str(x[0])][:n]: print(ms(v), k if isinstance(k, str) else "%s  %s" % k)
