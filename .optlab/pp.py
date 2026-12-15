#!/usr/bin/env python3
"""pp.py FILE.pprof.gz [N]: a pprof profile (Starlark CPU or memory) without Go: total, flat and cumulative by function,
flat by file:line, and by root frame (the rule or aspect implementation a sample ran under). Plain protobuf decoding."""
import collections, gzip, sys

def varint(b, i):
    r = s = 0
    while True:
        c = b[i]; i += 1; r |= (c & 0x7F) << s; s += 7
        if c < 0x80: return r, i

def fields(b):
    i = 0
    while i < len(b):
        k, i = varint(b, i); f, t = k >> 3, k & 7
        if t == 0: v, i = varint(b, i)
        elif t == 2: n, i = varint(b, i); v = b[i:i + n]; i += n
        elif t == 1: v = b[i:i + 8]; i += 8
        elif t == 5: v = b[i:i + 4]; i += 4
        else: raise ValueError(t)
        yield f, t, v

def ints(t, v):
    if t == 0: return [v]
    out, i = [], 0
    while i < len(v): x, i = varint(v, i); out.append(x)
    return out

def load(path):
    b = open(path, "rb").read()
    if b[:2] == b"\x1f\x8b": b = gzip.decompress(b)
    strs, samples, locs, funcs, types = [], [], {}, {}, []
    for f, t, v in fields(b):
        if f == 6: strs.append(v.decode("utf-8", "replace"))
        elif f == 1: types.append({g: x for g, _, x in fields(v)})
        elif f == 2:
            ls, vs = [], []
            for g, tt, x in fields(v):
                if g == 1: ls += ints(tt, x)
                elif g == 2: vs += [y - (1 << 64) if y >= 1 << 63 else y for y in ints(tt, x)]
            samples.append((ls, vs))
        elif f == 4:
            lid, lines = 0, []
            for g, tt, x in fields(v):
                if g == 1: lid = x
                elif g == 4: d = {h: y for h, _, y in fields(x)}; lines.append((d.get(1, 0), d.get(2, 0)))
            locs[lid] = lines
        elif f == 5:
            d = {g: x for g, _, x in fields(v)}; funcs[d.get(1, 0)] = (d.get(2, 0), d.get(4, 0))
    def frame(lid):
        fid, line = (locs.get(lid) or [(0, 0)])[0]; n, fn = funcs.get(fid, (0, 0))
        return strs[n] if n < len(strs) else "?", (strs[fn] if fn < len(strs) else "?"), line
    unit = [strs[t.get(2, 0)] for t in types]
    return [([frame(l) for l in ls], vs) for ls, vs in samples], unit

def report(path, n=30, idx=-1):
    samples, unit = load(path); tot = sum(v[idx] for _, v in samples) or 1
    flat, cum, lines, root, rootcum = (collections.Counter() for _ in range(5))
    for st, v in samples:
        x = v[idx]
        if not st: continue
        flat[st[0][0]] += x; lines[f"{st[0][1].split('/')[-1]}:{st[0][2]} {st[0][0]}"] += x
        for f in {s[0] for s in st}: cum[f] += x
        impl = next((s[0] for s in reversed(st) if s[0].endswith("_impl")), st[-1][0]); root[impl] += x
    sc = {"nanoseconds": 1e9, "microseconds": 1e6, "milliseconds": 1e3}.get(unit[idx] if unit else "", 1)
    u = "s" if sc != 1 else (unit[idx] if unit else "")
    print(f"{path}: {len(samples)} samples, total {tot / sc:.2f} {u} ({', '.join(unit)})")
    for title, c in (("flat by function", flat), ("cumulative by function", cum), ("flat by line", lines), ("by implementation (first *_impl from the root)", root)):
        print(f"-- {title}")
        for k, x in c.most_common(n): print(f"{x / sc:10.3f} {100 * x / tot:5.1f} %  {k}")

if __name__ == "__main__":
    report(sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 30)
