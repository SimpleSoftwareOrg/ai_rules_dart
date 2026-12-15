"""dexcls.py API_VERSIONS_XML NAME=APK ...: classes per dex of each APK, the platform (android.*) classes in it, their API
level (api-versions.xml `since`), what kind of type each is and how app classes use it (super type, interface), and the
set differences of all classes against the first APK."""
import collections, struct, sys, zipfile
import xml.etree.ElementTree as ET


def uleb(b, o):
    r = s = 0
    while True:
        x = b[o]; o += 1; r |= (x & 0x7F) << s; s += 7
        if x < 0x80:
            return r, o


def dex_classes(b):
    ssz, soff, tsz, toff = struct.unpack_from("<4I", b, 0x38)
    csz, coff = struct.unpack_from("<2I", b, 0x60)

    def st(i):
        off = struct.unpack_from("<I", b, soff + 4 * i)[0]; _, o = uleb(b, off); e = b.index(0, o)
        return b[o:e].decode("utf-8", "replace")

    def ty(i):
        return None if i == 0xFFFFFFFF else st(struct.unpack_from("<I", b, toff + 4 * i)[0])
    out = {}
    for i in range(csz):
        cls, acc, sup, ifo, _src, _ann, data, _sv = struct.unpack_from("<8I", b, coff + 32 * i)
        ifs = []
        if ifo:
            n = struct.unpack_from("<I", b, ifo)[0]
            ifs = [ty(struct.unpack_from("<H", b, ifo + 4 + 2 * k)[0]) for k in range(n)]
        nm = 0
        if data:
            o = data; f1, o = uleb(b, o); f2, o = uleb(b, o); m1, o = uleb(b, o); m2, o = uleb(b, o); nm = m1 + m2
        out[ty(cls)] = {"access": acc, "super": ty(sup), "ifaces": ifs, "methods": nm}
    return out


def platform(c):
    return c.startswith("Landroid/") and not c.startswith("Landroidx/")


def main():
    since = {}
    try:
        for c in ET.parse(sys.argv[1]).getroot().iter("class"):
            since["L" + c.get("name") + ";"] = int(c.get("since", "1"))
    except Exception as e:  # noqa
        print("api-versions.xml not read:", e)
    apks = [a.split("=", 1) for a in sys.argv[2:]]
    sets = []
    for name, path in apks:
        z = zipfile.ZipFile(path)
        allc = {}
        print(f"## {name}: {path}")
        for n in sorted((n for n in z.namelist() if n.endswith(".dex")), key=lambda n: (len(n), n)):
            cl = dex_classes(z.read(n))
            p = [c for c in cl if platform(c)]
            print(f"- {n}: {len(cl)} classes, {len(p)} android.*, {z.getinfo(n).file_size} B")
            allc.update(cl)
        plat = {c: v for c, v in allc.items() if platform(c)}
        if plat:
            lv = collections.Counter(since.get(c, 0) for c in plat)
            print(f"android.* classes: {len(plat)}; by API level (0 = not in api-versions.xml): {sorted(lv.items())}")
            kinds = collections.Counter(("interface" if v["access"] & 0x200 else "abstract" if v["access"] & 0x400 else "class") + f" methods={min(v['methods'], 1)}" for v in plat.values())
            print("kinds:", dict(kinds))
            used_super = collections.Counter(v["super"] for c, v in allc.items() if not platform(c) and v["super"] in plat)
            used_if = collections.Counter(i for c, v in allc.items() if not platform(c) for i in v["ifaces"] if i in plat)
            print(f"used as super class of app classes: {len(used_super)} of them ({sum(used_super.values())} subclasses); as interface: {len(used_if)} ({sum(used_if.values())} implementers)")
            print("super of most:", used_super.most_common(8)); print("interface of most:", used_if.most_common(8))
            print("sample:", sorted(plat)[:12])
            below = [c for c in plat if 0 < since.get(c, 0) <= 24]
            print(f"stubs of classes present at API <= 24: {len(below)} {sorted(below)[:5]}")
        sets.append(set(allc))
    for (n, _), s in zip(apks[1:], sets[1:]):
        a, b = sets[0] - s, s - sets[0]
        print(f"## classes {apks[0][0]} vs {n}: only {apks[0][0]} {len(a)} ({sum(platform(c) for c in a)} android.*), only {n} {len(b)} ({sum(platform(c) for c in b)} android.*)")
        print("  only first (non-android):", sorted(c for c in a if not platform(c))[:15])
        print("  only second (non-android):", sorted(c for c in b if not platform(c))[:15])


main()
