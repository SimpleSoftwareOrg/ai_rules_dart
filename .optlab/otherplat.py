"""otherplat.py: which Dart packages an iOS app compiles, links and ships.

  otherplat.py compiled EXECLOG.json OUT.tsv    DartKernel spawns of package modules: package, seconds (summed)
  otherplat.py uris FILE OUT.txt                 package names in `package:NAME/` strings of a binary (kernel or AOT)
  otherplat.py depfile OUT.txt FILE.d...         package names a stock frontend read (pub cache paths in its .d files)
  otherplat.py table COMPILED.tsv NAME=LIST...   the table: compiled seconds, then one column per list
"""
import collections, json, re, sys


def compiled(log, out):
    dec = json.JSONDecoder(); s = open(log).read(); i = 0; t = collections.defaultdict(float); n = collections.Counter()
    while i < len(s):
        while i < len(s) and s[i].isspace(): i += 1
        if i >= len(s): break
        o, i = dec.raw_decode(s, i)
        if o.get("mnemonic") != "DartKernel": continue
        outs = " ".join(f.get("path", "") for f in o.get("actualOutputs", [])) + " " + " ".join(o.get("listedOutputs", []))
        m = re.search(r"deps__([A-Za-z0-9_]+)/[^ ]*\.flutter(_registrant)?\.kmod", outs)
        if not m: continue
        k = m.group(1) + ("(registrant twin)" if m.group(2) else "")
        t[k] += float((o.get("metrics", {}).get("totalTime") or "0s").rstrip("s")); n[k] += 1
    with open(out, "w") as f:
        for k in sorted(t): f.write("%s\t%.2f\t%d\n" % (k, t[k], n[k]))
    print("DartKernel package modules: %d, %.1f s summed" % (len(t), sum(t.values())))


def uris(path, out):
    b = open(path, "rb").read()
    names = sorted(set(m.decode() for m in re.findall(rb"package:([a-z0-9_]+)/", b)))
    open(out, "w").write("\n".join(names) + "\n")
    print("%s: %d packages named" % (path, len(names)))


def depfile(out, *files):
    names = set()
    for p in files:
        names |= set(re.findall(r"/pub\.dev/([a-z0-9_]+)-\d", open(p, errors="replace").read()))
        names |= set(re.findall(r"/(?:packages|pkg)/([a-z0-9_]+)/lib/", open(p, errors="replace").read()))
    open(out, "w").write("\n".join(sorted(names)) + "\n")
    print("stock frontend read %d packages (%s)" % (len(names), " ".join(files)))


def table(comp, *cols):
    rows = [l.rstrip("\n").split("\t") for l in open(comp) if l.strip()]
    sets = []
    for c in cols:
        name, path = c.split("=", 1)
        try: sets.append((name, set(open(path).read().split())))
        except OSError: sets.append((name, None))
    print("| package | compiled s | " + " | ".join(n for n, _ in sets) + " |")
    print("|---|---|" + "---|" * len(sets))
    waste = 0.0; nw = 0
    for pkg, sec, _n in rows:
        base = pkg.split("(")[0]
        marks = ["?" if s is None else ("yes" if base in s else "**no**") for _, s in sets]
        print("| %s | %s | %s |" % (pkg, sec, " | ".join(marks)))
        if sets and sets[0][1] is not None and base not in sets[0][1]:
            waste += float(sec); nw += 1
    print()
    print("compiled but not in %s: %d modules, %.2f s summed" % (sets[0][0] if sets else "-", nw, waste))


if __name__ == "__main__":
    {"compiled": compiled, "uris": uris, "depfile": depfile, "table": table}[sys.argv[1]](*sys.argv[2:])
