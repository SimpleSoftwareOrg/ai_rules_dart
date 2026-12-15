"""dircmp.py NAME_A=DIR NAME_B=DIR: the files of two bundle directories by size (flutter_assets summed), files only in one, and the
ELF sections of the shared libraries and executables both have, where they differ."""
import os, re, subprocess, sys

(na, da), (nb, db) = (a.split("=", 1) for a in sys.argv[1:3])


def files(d):
    r = {}
    for root, _, fs in os.walk(d, followlinks=True):
        for f in fs:
            p = os.path.join(root, f); rel = os.path.relpath(p, d)
            k = "data/flutter_assets/*" if rel.startswith("data/flutter_assets/") else rel
            n, s = r.get(k, (0, 0)); r[k] = (n + 1, s + os.path.getsize(p))
    return r


fa, fb = files(da), files(db)
print(f"#### {na} ({sum(s for _, s in fa.values())} bytes) against {nb} ({sum(s for _, s in fb.values())} bytes)\n\n| file | {na} | {nb} | {nb} - {na} |\n|---|---|---|---|")
for k in sorted(set(fa) | set(fb), key=lambda k: -max(fa.get(k, (0, 0))[1], fb.get(k, (0, 0))[1])):
    a, b = fa.get(k, (0, 0)), fb.get(k, (0, 0))
    print(f"| {k} | {a[1]} ({a[0]}) | {b[1]} ({b[0]}) | {b[1] - a[1]:+d} |")


def sections(p):
    out = subprocess.run(["readelf", "-S", "-W", p], capture_output=True, text=True).stdout; s = {}
    for l in out.splitlines():
        m = re.match(r"\s*\[\s*\d+\]\s+(\S+)\s+\S+\s+[0-9a-f]+\s+[0-9a-f]+\s+([0-9a-f]+)", l)
        if m: s[m.group(1)] = int(m.group(2), 16)
    s["(symbols listed)"] = sum(1 for l in subprocess.run(["readelf", "-s", "-W", p], capture_output=True, text=True).stdout.splitlines() if re.match(r"\s*\d+:", l))
    return s


for k in sorted(set(fa) & set(fb)):
    pa, pb = os.path.join(da, k), os.path.join(db, k)
    if not os.path.isfile(pa) or open(pa, "rb").read(4) != b"\x7fELF": continue
    a, b = sections(pa), sections(pb)
    print(f"\n#### {k}\n\n| section | {na} | {nb} |\n|---|---|---|")
    for s in sorted(set(a) | set(b), key=lambda s: -max(a.get(s, 0), b.get(s, 0))):
        if a.get(s) != b.get(s) or s.startswith("("): print(f"| {s} | {a.get(s, '-')} | {b.get(s, '-')} |")
print()
