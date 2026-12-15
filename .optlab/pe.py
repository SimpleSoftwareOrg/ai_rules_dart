"""PE files for the exe lab: extract SNAPSHOT | show | rest A B (same bytes except the snapshot section and the fields that hold its size)."""
import struct, sys

def parse(b):
    pe = struct.unpack_from("<I", b, 0x3c)[0]; assert b[pe:pe + 4] == b"PE\0\0"
    coff = pe + 4; n, = struct.unpack_from("<H", b, coff + 2); osz, = struct.unpack_from("<H", b, coff + 16)
    opt = coff + 20; tab = opt + osz; secs = []
    for i in range(n):
        e = tab + 40 * i; name = b[e:e + 8].rstrip(b"\0").decode("latin1")
        vs, va, fs, fo = struct.unpack_from("<IIII", b, e + 8); ch, = struct.unpack_from("<I", b, e + 36)
        secs.append(dict(name=name, vsize=vs, vaddr=va, fsize=fs, foff=fo, ch=ch, entry=e))
    return dict(coff=coff, opt=opt, tab=tab, secs=secs, headers=struct.unpack_from("<I", b, opt + 60)[0], image=struct.unpack_from("<I", b, opt + 56)[0])

def snap(p, b):
    s = [x for x in p["secs"] if x["name"] == "snapshot"]; assert len(s) == 1, "no snapshot section"; return s[0]

cmd = sys.argv[1]
if cmd == "extract":
    b = open(sys.argv[2], "rb").read(); s = snap(parse(b), b)
    d = b[s["foff"]:s["foff"] + s["vsize"]]; assert d[:4] == b"\x7fELF", "snapshot is not ELF"; open(sys.argv[3], "wb").write(d)
    print(f"snapshot section: {s['vsize']} B at {s['foff']}, file {len(b)} B")
elif cmd == "show":
    b = open(sys.argv[2], "rb").read(); p = parse(b)
    print(f"{sys.argv[2]}: {len(b)} B, headers {p['headers']}, image {p['image']}")
    for s in p["secs"]: print(f"  {s['name']:10} vaddr {s['vaddr']:#x} vsize {s['vsize']} foff {s['foff']} fsize {s['fsize']} ch {s['ch']:#x}")
elif cmd == "rest":
    a = open(sys.argv[2], "rb").read(); b = open(sys.argv[3], "rb").read(); pa = parse(a); pb = parse(b)
    sa, sb = snap(pa, a), snap(pb, b); assert sa["foff"] == sb["foff"] and sa["vaddr"] == sb["vaddr"]
    ma, mb = bytearray(a[:sa["foff"]]), bytearray(b[:sb["foff"]])
    for m, p, s in ((ma, pa, sa), (mb, pb, sb)):
        for o in (s["entry"] + 8, s["entry"] + 16, p["opt"] + 56): m[o:o + 4] = b"\0\0\0\0"
    if ma != mb:
        i = next(i for i in range(min(len(ma), len(mb))) if ma[i] != mb[i]) if len(ma) == len(mb) else -1
        print(f"differ: lengths {len(ma)} {len(mb)}, first difference at {i}"); sys.exit(1)
    print(f"identical outside the snapshot: {len(ma)} B; snapshot A {sa['vsize']} B, B {sb['vsize']} B")
