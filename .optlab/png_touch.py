#!/usr/bin/env python3
"""png_touch.py PNG TEXT: rewrites PNG with a tEXt chunk `lab\\0TEXT` before IEND (any earlier lab chunk dropped): the same
pixels, other bytes (as a re-encoded golden from another machine or tool)."""
import struct, sys, zlib
p, text = sys.argv[1:3]
b = open(p, "rb").read(); assert b[:8] == b"\x89PNG\r\n\x1a\n", p
i, out = 8, [b[:8]]
def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
while i < len(b):
    n = struct.unpack(">I", b[i:i + 4])[0]; t = b[i + 4:i + 8]; d = b[i + 8:i + 8 + n]; i += 12 + n
    if t == b"tEXt" and d.startswith(b"lab\0"): continue
    if t == b"IEND": out.append(chunk(b"tEXt", b"lab\0" + text.encode()))
    out.append(chunk(t, d))
nb = b"".join(out); assert nb != b; open(p, "wb").write(nb)
