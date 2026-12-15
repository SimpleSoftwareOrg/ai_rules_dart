"""What a Bazel disk cache holds, by the action that wrote it.
Usage: dc.py DISK_CACHE SNAPSHOT_DIR EXECLOG...   (SNAPSHOT_DIR holds <n>-<step>.lst files: `size path` of the cas after each step)
Prints: blobs and bytes in cas/ and ac/; bytes by mnemonic, by kind of output, the largest blobs with their paths; growth per step."""
import collections, glob, json, os, re, sys

dc, snaps, logs = sys.argv[1], sys.argv[2], sys.argv[3:]


def blobs(root):
    out = {}
    for d, _, fs in os.walk(root):
        for f in fs:
            p = os.path.join(d, f)
            try: out[f] = os.path.getsize(p)
            except OSError: pass
    return out


cas = blobs(os.path.join(dc, "cas")); ac = blobs(os.path.join(dc, "ac"))
print(f"cas: {len(cas)} blobs, {sum(cas.values()) / 1e6:.1f} MB; ac: {len(ac)} entries, {sum(ac.values()) / 1e3:.1f} kB; other: {[x for x in os.listdir(dc) if x not in ('cas', 'ac')]}")


def spawns(path):
    txt = open(path).read(); dec = json.JSONDecoder(); i = 0; n = len(txt)
    while i < n:
        while i < n and txt[i] in " \r\n\t": i += 1
        if i >= n: break
        o, i = dec.raw_decode(txt, i); yield o


owner = {}  # hash -> (mnemonic, path, label, step)
spawn_rows = []
for lp in logs:
    step = os.path.basename(lp).replace(".json", "")
    for s in spawns(lp):
        m = s.get("mnemonic", "?"); lab = s.get("targetLabel", ""); rc = s.get("remoteCacheable", s.get("remotable", None))
        tot = 0
        for o in s.get("actualOutputs", []):
            h = (o.get("digest") or {}).get("hash"); sz = int((o.get("digest") or {}).get("sizeBytes", 0) or 0)
            if not h: continue
            tot += sz
            owner.setdefault(h, (m, o.get("path", ""), lab, step))
        spawn_rows.append((step, m, lab, s.get("cacheHit", False), rc, s.get("runner", ""), tot, len(s.get("actualOutputs", []))))
print(f"spawns in the logs: {len(spawn_rows)}; by step: {dict(collections.Counter(r[0] for r in spawn_rows))}")
nc = [r for r in spawn_rows if r[4] is False]
print(f"spawns not remote-cacheable: {len(nc)}: {collections.Counter(r[1] for r in nc).most_common(10)}")

by_m = collections.defaultdict(lambda: [0, 0]); by_k = collections.defaultdict(lambda: [0, 0]); unk = [0, 0]


def kind(p):
    p2 = re.sub(r"^bazel-out/[^/]+/(bin|testlogs)/", r"\1:", p)
    if p2.startswith("testlogs:"): return "testlogs/" + os.path.basename(p)
    ext = os.path.splitext(p)[1] or os.path.basename(p)
    ext = re.sub(r"[0-9a-f]{8,}", "#", ext)
    where = "external" if "/external/" in p or p2.startswith("bin:external") else "main"
    return f"{where} {ext}"


for h, sz in cas.items():
    if h in owner:
        m, p, lab, st = owner[h]; by_m[m][0] += 1; by_m[m][1] += sz; k = kind(p); by_k[k][0] += 1; by_k[k][1] += sz
    else:
        unk[0] += 1; unk[1] += sz
tot = sum(cas.values()) or 1
print("\nby mnemonic (blobs, MB, share):")
for m, (n, s) in sorted(by_m.items(), key=lambda x: -x[1][1]): print(f"  {m:32s} {n:5d} {s / 1e6:8.2f} MB {100 * s / tot:5.1f} %")
print(f"  {'(no output of a logged spawn)':32s} {unk[0]:5d} {unk[1] / 1e6:8.2f} MB {100 * unk[1] / tot:5.1f} %")
print("\nby kind of output:")
for k, (n, s) in sorted(by_k.items(), key=lambda x: -x[1][1])[:25]: print(f"  {k:40s} {n:5d} {s / 1e6:8.2f} MB")
print("\nlargest blobs:")
for h, sz in sorted(cas.items(), key=lambda x: -x[1])[:40]:
    m, p, lab, st = owner.get(h, ("?", "?", "", ""))
    print(f"  {sz / 1e6:7.2f} MB {m:24s} {st:10s} {p[:120]}")
unk_small = sorted(((sz, h) for h, sz in cas.items() if h not in owner), reverse=True)[:10]
print("\nlargest blobs of no logged output:", [(round(s / 1e6, 3), h[:12]) for s, h in unk_small])
# growth per step
prev = set()
for f in sorted(glob.glob(os.path.join(snaps, "*.lst"))):
    cur = {}
    for l in open(f):
        sz, p = l.split(None, 1); cur[os.path.basename(p.strip())] = int(sz)
    new = {h: s for h, s in cur.items() if h not in prev}
    bym = collections.defaultdict(int)
    for h, s in new.items(): bym[owner.get(h, ("?",))[0]] += s
    print(f"\nafter {os.path.basename(f)}: cas {len(cur)} blobs {sum(cur.values()) / 1e6:.1f} MB; new {len(new)} blobs {sum(new.values()) / 1e6:.2f} MB: " +
          ", ".join(f"{m} {s / 1e6:.2f}" for m, s in sorted(bym.items(), key=lambda x: -x[1])[:8]))
    prev = set(cur)
