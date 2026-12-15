"""elfcmp.py NAME_A=A.zip NAME_B=B.zip ENTRY...: the ELF sections of each named .so entry in both archives (readelf -S -W), side by side
where they differ, and the count of symbols in .symtab / .dynsym."""
import sys, zipfile, subprocess, tempfile, os, re

(na, fa), (nb, fb) = (a.split("=", 1) for a in sys.argv[1:3])
tmp = tempfile.mkdtemp()


def sections(z, entry, tag):
    try: data = zipfile.ZipFile(z).read(entry)
    except KeyError: return None
    p = os.path.join(tmp, tag + "-" + entry.replace("/", "_")); open(p, "wb").write(data)
    out = subprocess.run(["readelf", "-S", "-W", p], capture_output=True, text=True).stdout
    s = {}
    for l in out.splitlines():
        m = re.match(r"\s*\[\s*\d+\]\s+(\S+)\s+\S+\s+[0-9a-f]+\s+[0-9a-f]+\s+([0-9a-f]+)", l)
        if m: s[m.group(1)] = int(m.group(2), 16)
    syms = subprocess.run(["readelf", "-s", "-W", p], capture_output=True, text=True).stdout
    s["(symbols listed)"] = sum(1 for l in syms.splitlines() if re.match(r"\s*\d+:", l))
    s["(file)"] = len(data)
    return s


for entry in sys.argv[3:]:
    a, b = sections(fa, entry, "a"), sections(fb, entry, "b")
    if a is None or b is None: print(f"#### {entry}: in {na}: {a is not None}, in {nb}: {b is not None}\n"); continue
    print(f"#### {entry}\n\n| section | {na} | {nb} |\n|---|---|---|")
    for k in sorted(set(a) | set(b), key=lambda k: -max(a.get(k, 0), b.get(k, 0))):
        if a.get(k) != b.get(k) or k.startswith("("): print(f"| {k} | {a.get(k, '-')} | {b.get(k, '-')} |")
    print()
