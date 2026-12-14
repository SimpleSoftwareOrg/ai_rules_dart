"""same.py A.ipa B.ipa: the two archives hold the same files (path, sha256, mode)."""
import hashlib, sys, zipfile
def read(f): z = zipfile.ZipFile(f); return {i.filename: (hashlib.sha256(z.read(i)).hexdigest(), i.external_attr >> 16) for i in z.infolist() if not i.filename.endswith("/")}
a, b = map(read, sys.argv[1:]); d = sorted(k for k in a.keys() | b.keys() if a.get(k, (0,))[0] != b.get(k, (0,))[0]); m = sorted(k for k in a.keys() & b.keys() if a[k][1] != b[k][1])
print(f"{len(a)} and {len(b)} files, {len(d)} differ in content, {len(m)} only in mode; archives byte-identical: {open(sys.argv[1], 'rb').read() == open(sys.argv[2], 'rb').read()}"); print("\n".join(d[:20]))
for k in m[:5]: print(k, oct(a[k][1]), oct(b[k][1]))
