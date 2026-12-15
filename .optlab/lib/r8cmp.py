"""r8cmp.py NAME_A=DIR_A NAME_B=DIR_B: R8's reports of two release builds (configuration.txt, mapping.txt, seeds.txt, usage.txt in
each DIR): the keep rules each R8 run was given (as a set of normalised rules, with the file each came from), and how much of the
program each mapping covers."""
import collections, os, re, sys

(NA, DA), (NB, DB) = (a.split("=", 1) for a in sys.argv[1:3])


def src_key(path):
    p = path.replace("\\", "/")
    for pat in (r"transformed/(?:jetified-)?([^/]+?)/", r"/([^/]+?)\.(?:aar|jar)(?:!|/|$)", r"/(\w[\w.-]*?)/(?:android/)?(?:proguard|consumer)[^/]*$"):
        m = re.search(pat, p)
        if m: return re.sub(r"[-_]v?\d[\w.]*$", "", m.group(1))
    return os.path.basename(p)


def rules(path):
    """{normalised rule: set of source keys}, {source key: count}."""
    out, cur, per = collections.defaultdict(set), "(top)", collections.Counter()
    buf = []
    def flush():
        if buf:
            r = re.sub(r"\s+", " ", " ".join(buf)).strip()
            if r: out[r].add(cur); per[cur] += 1
            buf.clear()
    for line in open(path, errors="replace"):
        m = re.match(r"# The proguard configuration file for the following section is (.*)", line)
        if m: flush(); cur = src_key(m.group(1).strip()); continue
        if re.match(r"# End of content from", line): flush(); cur = "(top)"; continue
        line = line.split("#", 1)[0].rstrip()
        if not line.strip(): continue
        if line.lstrip().startswith("-"): flush()
        buf.append(line.strip())
    flush()
    return out, per


def mapping(path):
    classes, kept, members = 0, 0, 0
    names = set()
    for line in open(path, errors="replace"):
        if line.startswith("#"): continue
        if not line.startswith(" "):
            m = re.match(r"(\S+) -> (\S+):", line)
            if m: classes += 1; names.add(m.group(1)); kept += m.group(1) == m.group(2)
        else: members += 1
    return dict(classes=classes, kept_name=classes and kept, members=members, lines=sum(1 for _ in open(path, errors="replace"))), names


ra, pa = rules(os.path.join(DA, "configuration.txt")); rb, pb = rules(os.path.join(DB, "configuration.txt"))
print(f"#### R8 configuration: {NA} {len(ra)} distinct rules from {len(pa)} sources, {NB} {len(rb)} from {len(pb)}\n")
print("| source | " + NA + " rules | " + NB + " rules |\n|---|---|---|")
for k in sorted(set(pa) | set(pb)): print(f"| {k} | {pa.get(k, 0)} | {pb.get(k, 0)} |")
for x, y, nx in ((ra, rb, NA), (rb, ra, NB)):
    only = sorted(r for r in x if r not in y)
    print(f"\nrules only in {nx}: {len(only)}")
    for r in only[:80]: print(f"- `{r[:300]}` (from {', '.join(sorted(x[r]))})")
for f in ("seeds.txt", "usage.txt"):
    la = sum(1 for _ in open(os.path.join(DA, f), errors="replace")) if os.path.exists(os.path.join(DA, f)) else None
    lb = sum(1 for _ in open(os.path.join(DB, f), errors="replace")) if os.path.exists(os.path.join(DB, f)) else None
    print(f"\n{f}: lines {NA} {la}, {NB} {lb}")
    if la and lb:
        sa = set(l.strip() for l in open(os.path.join(DA, f), errors="replace")); sb = set(l.strip() for l in open(os.path.join(DB, f), errors="replace"))
        print(f"- only in {NA}: {len(sa - sb)} e.g. {sorted(sa - sb)[:15]}\n- only in {NB}: {len(sb - sa)} e.g. {sorted(sb - sa)[:15]}")
ma, na_ = mapping(os.path.join(DA, "mapping.txt")); mb, nb_ = mapping(os.path.join(DB, "mapping.txt"))
print(f"\nmapping {NA}: {ma}\nmapping {NB}: {mb}")
print(f"- classes mapped only in {NA}: {len(na_ - nb_)} e.g. {sorted(na_ - nb_)[:25]}\n- only in {NB}: {len(nb_ - na_)} e.g. {sorted(nb_ - na_)[:25]}")
