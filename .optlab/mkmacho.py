"""Writes an ad-hoc signed arm64 dylib: OUT TEXT_MB LOCAL_SYMBOLS."""
import hashlib, random, struct, sys
out, mb, nlocal = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
r = random.Random(7)
def pad(b, n): return b + b"\0" * (-len(b) % n)
def seg(name, vmaddr, vmsize, off, size, sects=b"", n=0):
    return struct.pack("<II16sQQQQiiII", 0x19, 72 + len(sects), name, vmaddr, vmsize, off, size, 5, 5, n, 0) + sects
text = mb << 20
syms, strs = [], bytearray(b"\0")
for i in range(nlocal):
    syms.append(struct.pack("<IBBHQ", len(strs), 0x0e, 1, 0, 0x4000 + i * 16)); strs += b"Precompiled_package_app_src_widget_%08d_build_closure\0" % i
for n in (b"_kDartVmSnapshotData", b"_kDartVmSnapshotInstructions", b"_kDartIsolateSnapshotData", b"_kDartIsolateSnapshotInstructions"):
    syms.append(struct.pack("<IBBHQ", len(strs), 0x0f, 1, 0, 0x4000)); strs += n + b"\0"
symb = b"".join(syms); strb = pad(bytes(strs), 16)
le = text; symoff = le; stroff = symoff + len(symb); sigoff = stroff + len(strb); sigoff += -sigoff % 16
slots = (sigoff + 4095) // 4096; ident = b"App\0"
cdlen = 88 + len(ident) + slots * 32; superlen = 12 + 8 + cdlen
sect = struct.pack("<16s16sQQIIIIIIII", b"__text", b"__TEXT", 0x4000, text - 0x4000, 0x4000, 14, 0, 0, 0x80000400, 0, 0, 0)
def idd(nm): b = pad(nm + b"\0", 8); return struct.pack("<IIIIII", 0xd, 24 + len(b), 24, 2, 0x10000, 0x10000) + b
cmds = [seg(b"__TEXT", 0, text, 0, text, sect, 1), seg(b"__LINKEDIT", text, 1 << 30, le, sigoff + superlen - le),
        idd(b"@rpath/App.framework/App"), struct.pack("<IIIIII", 2, 24, symoff, len(syms), stroff, len(strb)),
        struct.pack("<II18I", 0xb, 80, 0, nlocal, nlocal, 4, nlocal + 4, 0, *([0] * 12)),
        struct.pack("<IIIIII", 0x32, 24, 1, 0xb0000, 0xb0000, 0), struct.pack("<IIII", 0x1d, 16, sigoff, superlen)]
c = b"".join(cmds)
h = struct.pack("<IIIIIIII", 0xfeedfacf, 0x100000c, 0, 6, len(cmds), len(c), 0x85, 0)
b = bytearray(pad(h + c, 0x4000)); b += r.randbytes(text - len(b)); b += symb + strb; b += b"\0" * (sigoff - len(b))
cd = struct.pack(">IIIIIIIIIBBBBIIIIQQQQ", 0xfade0c02, cdlen, 0x20400, 2, 88 + len(ident), 88, 0, slots, sigoff, 32, 2, 0, 12, 0, 0, 0, 0, 0, 0, text, 0) + ident
cd += b"".join(hashlib.sha256(b[i:min(i + 4096, sigoff)]).digest() for i in range(0, sigoff, 4096))
assert len(cd) == cdlen
b += struct.pack(">IIIII", 0xfade0cc0, superlen, 1, 0, 20) + cd
open(out, "wb").write(b); print(out, len(b), "bytes,", len(syms), "symbols")
