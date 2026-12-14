"""fuzz.py OUTDIR COUNT ARCHIVE...: damaged and spliced copies of small archives, from a fixed seed."""
import gzip, io, os, random, sys, tarfile, zlib
out, count, src = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
rnd = random.Random(4); os.makedirs(out, exist_ok=True)
data = [open(p, "rb").read() for p in src]
def hostile():
    b = io.BytesIO(); t = tarfile.open(fileobj=b, mode="w", format=rnd.choice([tarfile.USTAR_FORMAT, tarfile.GNU_FORMAT, tarfile.PAX_FORMAT]))
    for i in range(rnd.randrange(1, 60)):
        n = rnd.choice(["a/%d", "lib/x%d.dart", "d/" * 40 + "%d"]) % i
        if rnd.random() < .04: n = rnd.choice(["../x", "/etc/x", "a/../../x"])
        ti = tarfile.TarInfo(n)
        k = rnd.random()
        if k < .05: ti.type = tarfile.SYMTYPE; ti.linkname = rnd.choice(["../b", "b", "../../b", "/etc", "x" * (90 if t.format == tarfile.USTAR_FORMAT else 150)])
        elif k < .07: ti.type = tarfile.LNKTYPE; ti.linkname = "a/0"
        d = b""
        if ti.type == tarfile.REGTYPE:
            n = rnd.choice([0, 1, 511, 512, 513, 9000, 70000]); d = rnd.randbytes(n) if rnd.random() < .5 else (b"import 'a%d.dart';\n" % i * n)[:n]
        ti.size = len(d); t.addfile(ti, io.BytesIO(d))
    t.close(); return b.getvalue()
def pack(raw):
    k = rnd.randrange(6)
    if k == 0: return raw
    c = zlib.compressobj(rnd.choice([0, 1, 6, 9]), zlib.DEFLATED, 31, 8, rnd.choice([zlib.Z_DEFAULT_STRATEGY, zlib.Z_FIXED, zlib.Z_HUFFMAN_ONLY, zlib.Z_RLE]))
    if k < 5: return c.compress(raw) + c.flush()
    cut = rnd.randrange(len(raw)); return gzip.compress(raw[:cut]) + gzip.compress(raw[cut:], 1)
for i in range(count):
    b = bytearray(rnd.choice(data) if rnd.random() < .5 else pack(hostile()))
    for _ in range(rnd.choice([0, 1, 1, 1, 2, 5])):
        k = rnd.randrange(7); p = rnd.randrange(len(b)) if b else 0
        if not b: break
        if k < 3: b[p] ^= 1 << rnd.randrange(8)
        elif k == 3: del b[p:]
        elif k == 4: b += bytes(rnd.choice([1, 7, 512, 1024]))
        elif k == 5: b += bytes([rnd.randrange(256)])
        else: del b[p:p + rnd.randrange(1, 9)]
    open(f"{out}/{i:05d}", "wb").write(b)
