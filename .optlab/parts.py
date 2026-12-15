"""parts.py LABEL=DIR [LABEL=DIR ...]: compares app bundles (or dSYM folders) by part: every file's size, grouped,
binaries' architectures and debug sections, duplicate files inside one bundle. Prints a markdown table."""
import collections, hashlib, os, subprocess, sys

def part(rel):
    p = rel.split("/")
    if "flutter_assets" in p:
        i = p.index("flutter_assets"); rest = p[i + 1:]
        sub = rest[0] if len(rest) > 1 else rest[0] if rest else ""
        if rest and rest[0] in ("fonts", "shaders", "packages", "assets"): sub = rest[0] + ("/" + rest[1] if rest[0] == "packages" and len(rest) > 2 else "")
        return "/".join(p[:i + 1]) + "/" + sub
    for k in ("_CodeSignature", "Headers", "Modules", "dSYMs", "_CodeSignature"):
        if k in p: return "/".join(p[:p.index(k) + 1])
    if len(p) > 3 and p[0] in ("Frameworks", "Contents") and p[1].endswith(".framework"): return "/".join(p[:3])
    if len(p) > 4 and p[0] == "Contents" and p[1] == "Frameworks": return "/".join(p[:4])
    return rel

def macho(path):
    try:
        with open(path, "rb") as f: m = f.read(4)
    except OSError: return ""
    if m not in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xce\xfa\xed\xfe"): return ""
    archs = subprocess.run(["lipo", "-archs", path], capture_output=True, text=True).stdout.strip()
    lc = subprocess.run(["otool", "-l", path], capture_output=True, text=True).stdout
    dwarf = "DWARF" if "__DWARF" in lc else ""
    sig = "signed" if "LC_CODE_SIGNATURE" in lc else "unsigned"
    nsym = len(subprocess.run(["nm", "-a", path], capture_output=True, text=True).stdout.splitlines())
    return f"{archs} {sig} {dwarf} {nsym} syms".replace("  ", " ")

sides = [a.split("=", 1) for a in sys.argv[1:]]
data = {}
for label, root in sides:
    files = {}
    for d, _, fs in os.walk(root):
        for f in fs:
            p = os.path.join(d, f)
            if os.path.islink(p): continue
            rel = os.path.relpath(p, root)
            files[rel] = (os.path.getsize(p), hashlib.sha256(open(p, "rb").read()).hexdigest(), macho(p))
    data[label] = files
    tot = sum(s for s, _, _ in files.values())
    print(f"#### {label}: {root}: {len(files)} files, {tot / 1e6:.3f} MB")
    by = collections.defaultdict(list)
    for rel, (s, h, _) in files.items(): by[h].append((rel, s))
    dup = [(v[0][1] * (len(v) - 1), [r for r, _ in v]) for v in by.values() if len(v) > 1 and v[0][1] > 0]
    for waste, rels in sorted(dup, reverse=True)[:15]: print(f"  duplicate {waste / 1e3:.1f} kB: {rels}")
labels = [l for l, _ in sides]
groups = collections.defaultdict(lambda: collections.defaultdict(int)); counts = collections.defaultdict(lambda: collections.defaultdict(int))
for l in labels:
    for rel, (s, _, _) in data[l].items(): groups[part(rel)][l] += s; counts[part(rel)][l] += 1
print("\n| part | " + " | ".join(labels) + " |\n|---|" + "---|" * len(labels))
for g in sorted(groups, key=lambda g: -max(groups[g].values())):
    print(f"| {g} | " + " | ".join(f"{groups[g][l] / 1e3:.1f} kB ({counts[g][l]})" if counts[g][l] else "-" for l in labels) + " |")
print("| total | " + " | ".join(f"{sum(s for s, _, _ in data[l].values()) / 1e6:.3f} MB" for l in labels) + " |")
print("\nMach-O files:")
for l in labels:
    for rel, (s, _, m) in sorted(data[l].items()):
        if m: print(f"  {l}: {rel} {s / 1e3:.1f} kB: {m}")
