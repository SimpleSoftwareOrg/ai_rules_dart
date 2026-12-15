"""zipcmp.py NAME_A=A.zip NAME_B=B.zip: what two archives hold, by group, and where they differ (entries only in one, and the
largest size differences of entries in both). Sizes in bytes: uncompressed / as stored."""
import sys, zipfile, os, collections

(na, fa), (nb, fb) = (a.split("=", 1) for a in sys.argv[1:3])
za, zb = zipfile.ZipFile(fa), zipfile.ZipFile(fb)
ea = {i.filename: i for i in za.infolist() if not i.is_dir()}
eb = {i.filename: i for i in zb.infolist() if not i.is_dir()}


def group(n):
    p = n.split("/")
    if "lib" in p[:2]: return "/".join(p[: p.index("lib") + 3])
    if n.endswith(".dex"): return "/".join(p[:-1] + ["*.dex"])
    if p[0] in ("res", "META-INF", "kotlin", "assets") or (len(p) > 1 and p[1] in ("res", "root", "assets")): return "/".join(p[:2]) + "/"
    return n


ga, gb = collections.defaultdict(lambda: [0, 0, 0]), collections.defaultdict(lambda: [0, 0, 0])
for e, g in ((ea, ga), (eb, gb)):
    for n, i in e.items(): r = g[group(n)]; r[0] += 1; r[1] += i.file_size; r[2] += i.compress_size
print(f"#### {na} ({os.path.getsize(fa)} bytes, {len(ea)} entries) against {nb} ({os.path.getsize(fb)} bytes, {len(eb)} entries)\n")
print(f"| group | {na}: entries, bytes, stored | {nb}: entries, bytes, stored | stored {nb} - {na} |\n|---|---|---|---|")
for k in sorted(set(ga) | set(gb), key=lambda k: -max(ga.get(k, [0, 0, 0])[2], gb.get(k, [0, 0, 0])[2])):
    a, b = ga.get(k, [0, 0, 0]), gb.get(k, [0, 0, 0])
    print(f"| {k} | {a[0]}, {a[1]}, {a[2]} | {b[0]}, {b[1]}, {b[2]} | {b[2] - a[2]:+d} |")
for x, y, nx in ((ea, eb, na), (eb, ea, nb)):
    only = sorted((n for n in x if n not in y), key=lambda n: -x[n].compress_size)
    print(f"\nonly in {nx}: {len(only)} entries, {sum(x[n].compress_size for n in only)} bytes stored")
    for n in only[:25]: print(f"- {n} {x[n].file_size}/{x[n].compress_size}")
both = [n for n in ea if n in eb]
diff = sorted(both, key=lambda n: -abs(eb[n].compress_size - ea[n].compress_size))
print(f"\nin both: {len(both)}; same bytes (CRC): {sum(ea[n].CRC == eb[n].CRC for n in both)}; largest differences of what is stored:")
for n in diff[:30]:
    a, b = ea[n], eb[n]
    if a.compress_size == b.compress_size and a.CRC == b.CRC: break
    print(f"- {n}: {na} {a.file_size}/{a.compress_size} ({'deflated' if a.compress_type else 'stored'}), {nb} {b.file_size}/{b.compress_size} ({'deflated' if b.compress_type else 'stored'}){'' if a.CRC != b.CRC else ', same bytes'}")
print()
