"""parity.py OUT BT BUNDLETOOL KEYSTORE bazel=APP.apk|aab stock=APP.apk|aab: Android output parity of two archives, entry by entry.

Prints a markdown report and writes the raw dumps to OUT/<name>-*.txt. BT is the build-tools directory (aapt2, apksigner,
zipalign), BUNDLETOOL a bundletool jar (AAB only), KEYSTORE a debug keystore (password android, alias androiddebugkey) that
signs the APK sets of both bundles alike. Every check is independent: one that fails prints its error and the next goes on.
"""
import collections, hashlib, os, re, struct, subprocess, sys, tempfile, traceback, zipfile
import xml.etree.ElementTree as ET

OUT, BT, BUNDLETOOL, KS = sys.argv[1:5]
(NA, FA), (NB, FB) = (a.split("=", 1) for a in sys.argv[5:7])
AAB = FA.endswith(".aab")
os.makedirs(OUT, exist_ok=True)
TMP = tempfile.mkdtemp()
ZA, ZB = zipfile.ZipFile(FA), zipfile.ZipFile(FB)
TAG = "aab" if AAB else "apk"


def run(cmd, **kw):
    r = subprocess.run(cmd, capture_output=True, text=True, **kw)
    return r.returncode, r.stdout, r.stderr


def save(name, side, text):
    p = os.path.join(OUT, f"{TAG}-{side}-{name}.txt")
    open(p, "w").write(text)
    return p


def setdiff(title, a, b, limit=60):
    a, b = set(a), set(b)
    oa, ob = sorted(a - b), sorted(b - a)
    print(f"\n**{title}**: {NA} {len(a)}, {NB} {len(b)}, in both {len(a & b)}; only in {NA} {len(oa)}, only in {NB} {len(ob)}")
    for side, items in ((NA, oa), (NB, ob)):
        for x in items[:limit]: print(f"- only {side}: `{x}`")
        if len(items) > limit: print(f"- ... {len(items) - limit} more only in {side}")
    return oa, ob


def check(fn):
    print(f"\n### {TAG}: {fn.__name__}")
    try: fn()
    except Exception: print("```\n" + traceback.format_exc()[-3000:] + "\n```")


# ---- manifest ---------------------------------------------------------------------------------------------------------
class El:
    def __init__(self, tag): self.tag, self.attrs, self.kids = tag, {}, []


def parse_xmltree(text):
    """aapt2 dump xmltree output -> El tree."""
    root, stack = None, []
    for line in text.splitlines():
        m = re.match(r"(\s*)([NEAT]): (.*)", line)
        if not m: continue
        ind, kind, rest = len(m.group(1)), m.group(2), m.group(3)
        while stack and stack[-1][0] >= ind: stack.pop()
        if kind == "E":
            e = El(re.sub(r"\s*\(line=\d+\)$", "", rest).strip())
            if stack: stack[-1][1].kids.append(e)
            elif root is None: root = e
            stack.append((ind, e))
        elif kind == "A" and stack:
            am = re.match(r"(?:(\S+?):)?([A-Za-z_][\w.-]*)(?:\(0x[0-9a-f]+\))?=(.*)$", rest)
            if not am:
                continue
            ns, name, val = am.groups()
            pre = "android:" if ns and "android" in ns else ("tools:" if ns and "tools" in ns else ("dist:" if ns and "distribution" in ns else ""))
            val = re.sub(r'\s*\(Raw: .*\)$', "", val).strip().strip('"')
            stack[-1][1].attrs[pre + name] = val
    return root


def parse_xml(text):
    def conv(x):
        e = El(x.tag)
        for k, v in x.attrib.items():
            if k.startswith("{"):
                ns, n = k[1:].split("}")
                k = ("android:" if "android" in ns else "tools:" if "tools" in ns else "dist:" if "distribution" in ns else ns + ":") + n
            e.attrs[k] = v
        e.kids = [conv(c) for c in x]
        return e
    return conv(ET.fromstring(text))


def canon(e):
    kids = sorted(canon(k) for k in e.kids)
    return e.tag + "[" + ",".join(f"{k}={v}" for k, v in sorted(e.attrs.items())) + "]" + ("{" + ";".join(kids) + "}" if kids else "")


def manifest_items(root):
    """Items of the manifest that a user sees: each child of <manifest> and of <application>, canonical (subtree included)."""
    items = {}
    for e in root.kids:
        if e.tag == "application":
            app_attrs = dict(e.attrs)
            items["application-attrs[" + ",".join(f"{k}={v}" for k, v in sorted(app_attrs.items())) + "]"] = None
            for c in e.kids: items["application/" + canon(c)] = None
        else:
            items[canon(e)] = None
    items["manifest-attrs[" + ",".join(f"{k}={v}" for k, v in sorted(root.attrs.items())) + "]"] = None
    return list(items)


def manifests():
    trees = []
    for side, f in ((NA, FA), (NB, FB)):
        if AAB:
            rc, out, err = run(["java", "-jar", BUNDLETOOL, "dump", "manifest", "--bundle", f])
            save("manifest", side, out + err); trees.append(parse_xml(out))
        else:
            rc, out, err = run([f"{BT}/aapt2", "dump", "xmltree", "--file", "AndroidManifest.xml", f])
            save("manifest", side, out + err); trees.append(parse_xmltree(out))
    a, b = (manifest_items(t) for t in trees)
    # Show the differences by element name: same tag+name on both sides but other attributes or children.
    oa, ob = setdiff("manifest items (children of manifest and application, whole subtree)", a, b, limit=0)
    key = lambda s: re.match(r"([^\[]*)\[(?:[^\]]*?android:name=([^,\]]*))?", s).groups()
    kb = collections.defaultdict(list)
    for s in ob: kb[key(s)].append(s)
    for s in oa:
        k = key(s)
        if k in kb:
            print(f"- DIFFERS `{k[0]} {k[1]}`:\n  - {NA}: `{s[:1500]}`\n  - {NB}: `{kb[k][0][:1500]}`")
            kb[k].pop(0)
            if not kb[k]: del kb[k]
        else: print(f"- only {NA}: `{s[:1500]}`")
    for k, v in kb.items():
        for s in v: print(f"- only {NB}: `{s[:1500]}`")
    for side, t in zip((NA, NB), trees):
        perms = sorted(e.attrs.get("android:name", "?") for e in t.kids if e.tag.startswith("uses-permission"))
        app = next((e for e in t.kids if e.tag == "application"), El("application"))
        comps = collections.Counter(c.tag for c in app.kids)
        exp = sum(1 for c in app.kids if str(c.attrs.get("android:exported", "")).endswith(("true", "0xffffffff")))
        print(f"- {side}: {len(perms)} permissions, components {dict(comps)}, exported true {exp}")


# ---- resources ----------------------------------------------------------------------------------------------------------
def resources():
    sets = []
    for side, f in ((NA, FA), (NB, FB)):
        if AAB: rc, out, err = run(["java", "-jar", BUNDLETOOL, "dump", "resources", "--bundle", f, "--values"])
        else: rc, out, err = run([f"{BT}/aapt2", "dump", "resources", f])
        save("resources", side, out + err)
        names, vals, cur = set(), set(), None
        for l in out.splitlines():
            m = re.match(r"\s*resource 0x[0-9a-f]+ (\S+)", l) or re.match(r"\s*0x[0-9a-f]{8} - (\S+)", l)
            if m: cur = m.group(1); names.add(cur); continue
            if cur and l.strip(): vals.add(cur + " " + re.sub(r"0x7f[0-9a-f]{6}", "ID", l.strip()))
        sets.append((names, vals))
    setdiff("resource names", sets[0][0], sets[1][0], limit=40)
    setdiff("resource values per config (ids masked)", sets[0][1], sets[1][1], limit=40)


# ---- entries --------------------------------------------------------------------------------------------------------------
def entries(z):
    return {i.filename: i for i in z.infolist() if not i.is_dir()}


def res_entries():
    ea, eb = entries(ZA), entries(ZB)
    pre = "base/res/" if AAB else "res/"
    ra = {n: ea[n].CRC for n in ea if n.startswith(pre)}
    rb = {n: eb[n].CRC for n in eb if n.startswith(pre)}
    setdiff("res/ entries", ra, rb, limit=40)
    same = sum(1 for n in ra if n in rb and ra[n] == rb[n])
    print(f"- res/ entries in both with the same bytes: {same} of {len(set(ra) & set(rb))}")
    dens = lambda r: collections.Counter(re.sub(r"^.*?res/([^/]+)/.*$", r"\1", n) for n in r)
    print(f"- res dirs {NA}: {dict(sorted(dens(ra).items()))}\n- res dirs {NB}: {dict(sorted(dens(rb).items()))}")
    asp = "base/assets/" if AAB else "assets/"
    aa = {n: ea[n].CRC for n in ea if n.startswith(asp)}
    ab = {n: eb[n].CRC for n in eb if n.startswith(asp)}
    setdiff("assets/ entries", aa, ab, limit=40)
    for n in sorted(set(aa) & set(ab)):
        if aa[n] != ab[n]: print(f"- assets differ in bytes: `{n}` {NA} {ea[n].file_size} B, {NB} {eb[n].file_size} B")
    others = lambda e: {n for n in e if not n.startswith((pre, asp)) and "/lib/" not in "/" + n and not n.endswith(".dex")}
    oa, ob = setdiff("other entries (java resources, META-INF, BUNDLE-METADATA, root)", others(ea), others(eb), limit=60)
    for n in sorted(others(ea) & others(eb)):
        if ea[n].CRC != eb[n].CRC: print(f"- other entry differs in bytes: `{n}` {NA} {ea[n].file_size} B, {NB} {eb[n].file_size} B")
    for side, e in ((NA, ea), (NB, eb)):
        for n in ("META-INF/com/android/build/gradle/app-metadata.properties", "base/root/META-INF/com/android/build/gradle/app-metadata.properties",
                  "BUNDLE-METADATA/com.android.tools.build.gradle/app-metadata.properties"):
            if n in e: print(f"- {side} `{n}`: `{(ZA if side == NA else ZB).read(n).decode(errors='replace').strip()}`")


# ---- dex ----------------------------------------------------------------------------------------------------------------
def uleb(b, o):
    r = s = 0
    while True:
        x = b[o]; o += 1; r |= (x & 0x7F) << s; s += 7
        if x < 0x80: return r, o


def dex_info(b):
    (ssz, soff, tsz, toff, psz, poff, fsz, foff, msz, moff, csz, coff) = struct.unpack_from("<12I", b, 0x38)
    def string(i):
        off = struct.unpack_from("<I", b, soff + 4 * i)[0]
        _, o = uleb(b, off); e = b.index(0, o); return b[o:e].decode("utf-8", "replace")
    classes = []
    for i in range(csz):
        t = struct.unpack_from("<I", b, coff + 32 * i)[0]
        classes.append(string(struct.unpack_from("<I", b, toff + 4 * t)[0]))
    return dict(strings=ssz, types=tsz, fields=fsz, methods=msz, classes=csz, version=b[4:7].decode()), classes


def dex():
    res = []
    for side, z in ((NA, ZA), (NB, ZB)):
        names = sorted(n for n in entries(z) if n.endswith(".dex"))
        tot, cls = collections.Counter(), set()
        for n in names:
            info, c = dex_info(z.read(n)); cls |= set(c)
            print(f"- {side} `{n}`: {info}")
            for k in ("strings", "types", "fields", "methods", "classes"): tot[k] += info[k]
        print(f"- {side}: {len(names)} dex files, total {dict(tot)}")
        res.append(cls)
    oa, ob = setdiff("dex classes", res[0], res[1], limit=50)
    pk = lambda c: "/".join(c.strip("L;").split("/")[:3])
    for side, o in ((NA, oa), (NB, ob)):
        if o: print(f"- packages of classes only in {side}: {collections.Counter(pk(c) for c in o).most_common(25)}")


# ---- native libraries ---------------------------------------------------------------------------------------------------
def native():
    for side, z, f in ((NA, ZA, FA), (NB, ZB, FB)):
        print(f"\n{side}:\n\n| entry | size | stored | zip data offset % 16384 | LOAD align (min) | .symtab | .debug_* | build-id | sha1 |\n|---|---|---|---|---|---|---|---|---|")
        for i in sorted(z.infolist(), key=lambda i: i.filename):
            if not i.filename.endswith(".so"): continue
            data = z.read(i.filename)
            p = os.path.join(TMP, "x.so"); open(p, "wb").write(data)
            with open(f, "rb") as fh:
                fh.seek(i.header_offset); h = fh.read(30); nlen, xlen = struct.unpack_from("<HH", h, 26)
            off = i.header_offset + 30 + nlen + xlen
            _, ph, _ = run(["readelf", "-lW", p]); _, sh, _ = run(["readelf", "-SW", p]); _, nt, _ = run(["readelf", "-n", p])
            aligns = [int(m, 16) for m in re.findall(r"^\s*LOAD\s+\S+\s+\S+\s+\S+\s+\S+\s+\S+\s+\S+\s+(0x[0-9a-f]+)", ph, re.M)]
            secs = re.findall(r"^\s*\[\s*\d+\]\s+(\S+)", sh, re.M)
            bid = re.search(r"Build ID: (\S+)", nt)
            print(f"| {i.filename} | {i.file_size} | {'stored' if i.compress_type == 0 else 'deflated'} | {off % 16384 if i.compress_type == 0 else '-'} | "
                  f"{min(aligns) if aligns else '?'} | {'.symtab' in secs} | {sum(s.startswith('.debug') for s in secs)} | {bid.group(1)[:12] if bid else '-'} | {hashlib.sha1(data).hexdigest()[:10]} |")
    la = {i.filename: i.CRC for i in ZA.infolist() if i.filename.endswith(".so")}
    lb = {i.filename: i.CRC for i in ZB.infolist() if i.filename.endswith(".so")}
    setdiff("native libraries", la, lb)
    print(f"- same bytes: {[n for n in la if n in lb and la[n] == lb[n]]}")
    if not AAB:
        for side, f in ((NA, FA), (NB, FB)):
            rc, out, err = run([f"{BT}/zipalign", "-c", "-P", "16", "-v", "4", f])
            bad = [l for l in out.splitlines() if "BAD" in l]
            print(f"- zipalign -c -P 16 -v 4 {side}: rc {rc}, {len(bad)} BAD lines {bad[:8]} {out.splitlines()[-1:] if out else err[-300:]}")


# ---- signing ------------------------------------------------------------------------------------------------------------
def signing():
    for side, f, z in ((NA, FA, ZA), (NB, FB, ZB)):
        meta = sorted(n for n in entries(z) if n.startswith("META-INF/") and re.search(r"\.(SF|RSA|DSA|EC|MF)$", n))
        print(f"- {side} signature entries: {meta}")
        if AAB: continue
        rc, out, err = run([f"{BT}/apksigner", "verify", "--verbose", "--print-certs", f])
        save("apksigner", side, out + err)
        keep = [l for l in (out + err).splitlines() if re.search(r"Verified using|Number of signers|DN:|key algorithm|key size|WARNING|ERROR|DOES NOT", l)]
        print(f"- {side} apksigner rc {rc}: " + "; ".join(sorted(set(k.strip() for k in keep)))[:1500])


# ---- bundle ---------------------------------------------------------------------------------------------------------------
def bundle():
    sizes = {}
    for side, f in ((NA, FA), (NB, FB)):
        rc, out, err = run(["java", "-jar", BUNDLETOOL, "dump", "config", "--bundle", f]); save("config", side, out + err)
        print(f"- {side} BundleConfig:\n```\n{out.strip()[:3000]}\n```")
        rc, out, err = run(["java", "-jar", BUNDLETOOL, "validate", "--bundle", f]); save("validate", side, out + err)
        print(f"- {side} bundletool validate rc {rc} {err.strip()[-500:]}")
        apks = os.path.join(TMP, side + ".apks")
        rc, out, err = run(["java", "-jar", BUNDLETOOL, "build-apks", "--bundle", f, "--output", apks, "--ks", KS, "--ks-pass", "pass:android",
                            "--ks-key-alias", "androiddebugkey", "--key-pass", "pass:android", "--overwrite"])
        print(f"- {side} build-apks rc {rc} {err.strip()[-800:]}")
        if rc: continue
        z = zipfile.ZipFile(apks); names = sorted(n for n in z.namelist() if n.endswith(".apk"))
        sizes[side] = {n: z.getinfo(n).file_size for n in names}
        rc, out, err = run(["java", "-jar", BUNDLETOOL, "get-size", "total", "--apks", apks, "--dimensions", "ABI,SCREEN_DENSITY,SDK"])
        save("getsize", side, out + err)
        print(f"- {side} get-size total (ABI, density, SDK; bytes min,max download):\n```\n{out.strip()[:2500]}\n```")
    if len(sizes) == 2:
        setdiff("APKs in the APK set (build-apks --mode=default)", sizes[NA], sizes[NB], limit=80)
        for n in sorted(set(sizes[NA]) & set(sizes[NB])):
            d = sizes[NB][n] - sizes[NA][n]
            if abs(d) > 1024: print(f"- `{n}`: {NA} {sizes[NA][n]}, {NB} {sizes[NB][n]} ({d:+d})")


# ---- groups ---------------------------------------------------------------------------------------------------------------
def groups():
    rc, out, err = run([sys.executable, os.path.join(os.path.dirname(__file__), "zipcmp.py"), f"{NA}={FA}", f"{NB}={FB}"])
    print(out + err[-2000:])


print(f"## {TAG}: {NA} {os.path.getsize(FA)} B against {NB} {os.path.getsize(FB)} B")
for fn in (groups, manifests, res_entries, resources, dex, native, signing) + ((bundle,) if AAB else ()):
    check(fn)
