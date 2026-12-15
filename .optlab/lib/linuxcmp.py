"""linuxcmp.py NAME_A=DIR_A NAME_B=DIR_B: two Linux desktop bundles, file by file: size and bytes; for every ELF file its type,
RUNPATH/RPATH, NEEDED, whether it carries .symtab and .debug_* sections, build-id; the native-assets manifest of each."""
import hashlib, os, re, subprocess, sys

(NA, DA), (NB, DB) = (a.split("=", 1) for a in sys.argv[1:3])


def tree(d):
    out = {}
    for r, ds, fs in os.walk(d):
        for f in fs + [x for x in ds if os.path.islink(os.path.join(r, x))]:
            p = os.path.join(r, f); rel = os.path.relpath(p, d)
            if os.path.islink(p): out[rel] = ("link", os.readlink(p), None)
            else:
                b = open(p, "rb").read(); out[rel] = ("file", len(b), hashlib.sha1(b).hexdigest()[:10], oct(os.stat(p).st_mode & 0o777))
    return out


def elf(p):
    with open(p, "rb") as f:
        if f.read(4) != b"\x7fELF": return None
    _, h, _ = sh(["readelf", "-hW", p]); _, d, _ = sh(["readelf", "-dW", p]); _, s, _ = sh(["readelf", "-SW", p]); _, n, _ = sh(["readelf", "-n", p])
    _, l, _ = sh(["readelf", "-lW", p])
    secs = re.findall(r"^\s*\[\s*\d+\]\s+(\S+)", s, re.M)
    return dict(type=(re.search(r"Type:\s+(\S+)", h) or [None, "?"])[1],
                runpath=";".join(re.findall(r"\((?:RUNPATH|RPATH)\).*?\[(.*?)\]", d)) or "-",
                needed=",".join(re.findall(r"\(NEEDED\).*?\[(.*?)\]", d)),
                symtab=".symtab" in secs, debug=sum(x.startswith(".debug") for x in secs),
                buildid=(re.search(r"Build ID: (\S+)", n) or [None, "-"])[1][:12],
                interp=(re.search(r"Requesting program interpreter: (\S+)\]", l) or [None, "-"])[1],
                align=",".join(sorted(set(re.findall(r"^\s*LOAD\s+(?:\S+\s+){6}(0x[0-9a-f]+)", l, re.M)))))


def sh(c):
    r = subprocess.run(c, capture_output=True, text=True); return r.returncode, r.stdout, r.stderr


ta, tb = tree(DA), tree(DB)
print(f"#### {NA} {DA}: {len(ta)} files, {sum(v[1] for v in ta.values() if v[0] == 'file')} B; {NB} {DB}: {len(tb)} files, {sum(v[1] for v in tb.values() if v[0] == 'file')} B\n")
print(f"| path | {NA} | {NB} | same bytes |\n|---|---|---|---|")
for k in sorted(set(ta) | set(tb)):
    a, b = ta.get(k), tb.get(k)
    if k.startswith("data/flutter_assets/") and a and b and a[2] == b[2]: continue
    print(f"| {k} | {a[1:] if a else '-'} | {b[1:] if b else '-'} | {bool(a and b and a[2] == b[2])} |")
fa = [k for k in ta if k.startswith("data/flutter_assets/")]; fb = [k for k in tb if k.startswith("data/flutter_assets/")]
print(f"\nflutter_assets: {NA} {len(fa)} files, {NB} {len(fb)}; same bytes in both: {sum(1 for k in fa if k in tb and ta[k][2] == tb[k][2])}")
print(f"\n| ELF | side | type | RUNPATH | NEEDED | .symtab | .debug | build-id | interp | LOAD align |\n|---|---|---|---|---|---|---|---|---|---|")
for k in sorted(set(ta) | set(tb)):
    for side, d, t in ((NA, DA, ta), (NB, DB, tb)):
        if k in t and t[k][0] == "file":
            e = elf(os.path.join(d, k))
            if e: print(f"| {k} | {side} | {e['type']} | {e['runpath']} | {e['needed']} | {e['symtab']} | {e['debug']} | {e['buildid']} | {e['interp']} | {e['align']} |")
for side, d in ((NA, DA), (NB, DB)):
    for r, ds, fs in os.walk(d):
        for f in fs:
            if f == "NativeAssetsManifest.json" or f == "AssetManifest.json":
                p = os.path.join(r, f); print(f"\n{side} {os.path.relpath(p, d)}:\n```\n{open(p, errors='replace').read()[:3000]}\n```")
