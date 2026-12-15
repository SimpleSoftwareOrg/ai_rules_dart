"""ndknote.py LIB...: the Android API level and NDK of each ELF library (.note.android.ident), whether it uses ELF TLS
(a PT_TLS segment, Android 10+ only) or emulated TLS, and the libc symbol versions it needs (lib/verneed.py)."""
import struct, subprocess, sys, os
for p in sys.argv[1:]:
    b = open(p, "rb").read(); i = b.find(b"Android\x00")
    api = struct.unpack_from("<I", b, i + 8)[0] if i >= 0 else None
    ndk = b[i + 12:i + 76].split(b"\x00")[0].decode(errors="replace") if i >= 0 else "-"
    c64 = b[4] == 2
    phoff = struct.unpack_from("<Q" if c64 else "<I", b, 0x20 if c64 else 0x1C)[0]
    phentsize, phnum = struct.unpack_from("<HH", b, 0x36 if c64 else 0x2A)
    tls = any(struct.unpack_from("<I", b, phoff + k * phentsize)[0] == 7 for k in range(phnum))
    print(f"{p}: API {api}, NDK {ndk}, {'ELF TLS (PT_TLS)' if tls else 'no PT_TLS'}, {'emutls' if b'__emutls_get_address' in b else 'no emutls'}, {len(b)} B", flush=True)
    subprocess.run([sys.executable, os.path.join(os.path.dirname(__file__), "verneed.py"), p])
