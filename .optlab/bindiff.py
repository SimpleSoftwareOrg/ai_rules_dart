"""bindiff.py A B: where two builds of one Mach-O executable differ. Lists the differing byte ranges, the load-command
region each falls in (segment/section, symbol table, string table, code signature, LC_NOTE payload), and the printable
text of both files around each range (a temporary path shows up there)."""
import re, struct, sys

def regions(b):
    out = []
    if b[:4] != b"\xcf\xfa\xed\xfe": return [(0, len(b), "not a 64-bit Mach-O")]
    ncmds, sizeofcmds = struct.unpack_from("<II", b, 16)
    out.append((0, 32 + sizeofcmds, "header + load commands"))
    off = 32
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", b, off)
        if cmd == 0x19:  # LC_SEGMENT_64
            seg = b[off + 8:off + 24].rstrip(b"\0").decode()
            fileoff, filesize = struct.unpack_from("<QQ", b, off + 40)
            nsect = struct.unpack_from("<I", b, off + 64)[0]
            for i in range(nsect):
                s = off + 72 + 80 * i
                sect = b[s:s + 16].rstrip(b"\0").decode(); so, ssz = struct.unpack_from("<I", b, s + 48)[0], struct.unpack_from("<Q", b, s + 40)[0]
                if so: out.append((so, so + ssz, f"{seg},{sect}"))
            out.append((fileoff, fileoff + filesize, f"segment {seg}"))
        elif cmd == 0x2:  # LC_SYMTAB
            symoff, nsyms, stroff, strsize = struct.unpack_from("<IIII", b, off + 8)
            out.append((symoff, symoff + 16 * nsyms, "symbol table")); out.append((stroff, stroff + strsize, "string table"))
        elif cmd == 0x1d:  # LC_CODE_SIGNATURE
            d, s = struct.unpack_from("<II", b, off + 8); out.append((d, d + s, "code signature"))
        elif cmd == 0x31:  # LC_NOTE
            owner = b[off + 8:off + 24].rstrip(b"\0").decode(); d, s = struct.unpack_from("<QQ", b, off + 24)
            out.append((d, d + s, f"LC_NOTE {owner} payload"))
        off += size
    return out

def where(regs, o):
    hits = [r for r in regs if r[0] <= o < r[1]]
    return min(hits, key=lambda r: r[1] - r[0])[2] if hits else "outside every region"

def text(b, lo, hi):
    w = b[max(0, lo - 80):hi + 80]
    return [m.decode() for m in re.findall(rb"[ -~]{6,}", w)][:4]

a, c = open(sys.argv[1], "rb").read(), open(sys.argv[2], "rb").read()
print(f"sizes {len(a)} / {len(c)}")
if a == c: print("IDENTICAL"); sys.exit(0)
n = min(len(a), len(c)); diff = [i for i in range(n) if a[i] != c[i]]
ranges = []
for i in diff:
    if ranges and i - ranges[-1][1] <= 16: ranges[-1][1] = i + 1
    else: ranges.append([i, i + 1])
regs = regions(a)
print(f"{len(diff)} differing bytes in {len(ranges)} ranges")
by = {}
for lo, hi in ranges: by.setdefault(where(regs, lo), []).append((lo, hi))
for w, rs in by.items():
    print(f"  {w}: {len(rs)} ranges, {sum(h - l for l, h in rs)} bytes, e.g. at {rs[0][0]:#x}")
    if "signature" not in w:
        for lo, hi in rs[:3]: print(f"      A: {text(a, lo, hi)}\n      B: {text(c, lo, hi)}")
paths = lambda b: sorted(set(m.decode() for m in re.findall(rb"/[ -~]*(?:snapshot|tmp|/T/|dart_)[ -~]*", b)))
print("  path-like strings only in A:", [p for p in paths(a) if p not in paths(c)][:6])
print("  path-like strings only in B:", [p for p in paths(c) if p not in paths(a)][:6])
