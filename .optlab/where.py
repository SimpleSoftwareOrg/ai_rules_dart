"""where.py A B: where two files differ: runtime part, ELF snapshot part (after the 64 KiB-aligned offset in the 16-byte
trailer) or trailer; for each run of differing bytes, the offset and the printable text around it in both files."""
import re, sys
a = open(sys.argv[1], "rb").read(); b = open(sys.argv[2], "rb").read()
print(f"sizes {len(a)} {len(b)}")
off = int.from_bytes(a[-16:-8], "little") if a[-8:-4] == b"\xdc\xdc\xf6\xf6"[:0] or True else None
off = int.from_bytes(a[-16:-8], "little")
print(f"snapshot offset (trailer) {off}")
n = min(len(a), len(b)); runs = []; i = 0
while i < n:
    if a[i] != b[i]:
        j = i
        while j < n and a[j] != b[j]: j += 1
        runs.append((i, j)); i = j
    else: i += 1
print(f"{len(runs)} differing runs, {sum(j - i for i, j in runs)} bytes")
def txt(x, i, j): return re.sub(rb"[^ -~]", b".", x[max(0, i - 48):j + 48]).decode()
for i, j in runs[:12]:
    part = "runtime" if i < off else ("trailer" if i >= len(a) - 16 else "snapshot+%d" % (i - off))
    print(f"@{i} len {j - i} ({part})\n   A: {txt(a, i, j)}\n   B: {txt(b, i, j)}")
