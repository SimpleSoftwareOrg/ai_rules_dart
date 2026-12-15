"""zipcmp.py A.zip B.zip: equal bytes, or the entries (name, mode, crc, size) that differ."""
import sys, zipfile
a, b = sys.argv[1:3]
if open(a, "rb").read() == open(b, "rb").read(): print(f"IDENTICAL bytes: {a.split('/bin/')[-1]}"); sys.exit(0)
def ents(p): return {i.filename: (oct(i.external_attr >> 16), i.CRC, i.file_size) for i in zipfile.ZipFile(p).infolist()}
ea, eb = ents(a), ents(b)
print(f"DIFFERENT bytes: {len(ea)} vs {len(eb)} entries")
for k in sorted(set(ea) | set(eb)):
    if ea.get(k) != eb.get(k): print(f"   {k}: {ea.get(k)} vs {eb.get(k)}")
sys.exit(1)
