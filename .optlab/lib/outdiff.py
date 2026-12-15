#!/usr/bin/env python3
"""outdiff.py ROOT_A ROOT_B FIRST.json SECOND.json: for spawns with an equal key whose outputs differ, and for spawns whose key
differs but outputs too, up to 3 per mnemonic: what differs inside the files (zip: entries, times, CRCs, order; else the
first differing byte and the strings around it). ROOT_x are the execution roots (or snapshots of them)."""
import collections, json, os, sys, zipfile

sys.path.insert(0, os.path.dirname(__file__))
from cachecmp import index  # noqa: E402

ra, rb, f1, f2 = sys.argv[1:5]
one, two = index(f1), index(f2)
seen = collections.Counter()


def show(pa, pb):
    if not (os.path.isfile(pa) and os.path.isfile(pb)): return f"missing: {os.path.isfile(pa)} {os.path.isfile(pb)}"
    a, b = open(pa, "rb").read(), open(pb, "rb").read()
    if a == b: return "same bytes on disk"
    if a[:2] == b"PK" and b[:2] == b"PK":
        try:
            za, zb = zipfile.ZipFile(pa), zipfile.ZipFile(pb)
            ia = {i.filename: i for i in za.infolist()}; ib = {i.filename: i for i in zb.infolist()}
            out = []
            if [i.filename for i in za.infolist()] != [i.filename for i in zb.infolist()]:
                out.append(f"entry ORDER or set differs (only A {sorted(set(ia) - set(ib))[:3]}, only B {sorted(set(ib) - set(ia))[:3]})")
            t = [n for n in ia if n in ib and ia[n].date_time != ib[n].date_time]
            if t: out.append(f"{len(t)} entry TIMES differ, e.g. {t[0]} {ia[t[0]].date_time} vs {ib[t[0]].date_time}")
            c = [n for n in ia if n in ib and ia[n].CRC != ib[n].CRC]
            if c:
                n = c[0]; x, y = za.read(n), zb.read(n); k = next((j for j in range(min(len(x), len(y))) if x[j] != y[j]), min(len(x), len(y)))
                out.append(f"{len(c)} entry CONTENTS differ, e.g. {n} at byte {k}: {x[max(0, k - 40):k + 60]!r} vs {y[max(0, k - 40):k + 60]!r}")
            e = [n for n in ia if n in ib and (ia[n].extra != ib[n].extra or ia[n].external_attr != ib[n].external_attr or ia[n].compress_type != ib[n].compress_type)]
            if e: out.append(f"{len(e)} entry headers differ (extra/attr/compression), e.g. {e[0]}")
            return "; ".join(out) or "zip: entries equal, bytes differ elsewhere (comment, signature block, alignment)"
        except zipfile.BadZipFile:
            pass
    k = next((j for j in range(min(len(a), len(b))) if a[j] != b[j]), min(len(a), len(b)))
    return f"sizes {len(a)} vs {len(b)}, first difference at byte {k}: {a[max(0, k - 50):k + 70]!r} vs {b[max(0, k - 50):k + 70]!r}"


for k, s in two.items():
    f = one.get(k)
    if f is None or f["out"] == s["out"]: continue
    if seen[s["m"]] >= 3: continue
    seen[s["m"]] += 1
    eq = f["in"] == s["in"] and f["args"] == s["args"] and f["env"] == s["env"]
    for p in sorted(p for p in s["out"] if f["out"].get(p) != s["out"].get(p))[:2]:
        print(f"- {s['m']} {s['t']} ({'key equal' if eq else 'key differs'}) {p}: {show(os.path.join(ra, p), os.path.join(rb, p))[:900]}")
