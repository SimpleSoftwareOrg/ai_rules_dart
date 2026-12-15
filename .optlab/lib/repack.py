"""repack.py IN.apk SEED.dill OUT.apk: IN with assets/flutter_assets/kernel_blob.bin replaced by SEED (same method), every other entry
copied as it is (unaligned: zipalign after it, then sign)."""
import sys, zipfile, time
t = time.perf_counter(); src, seed, out = sys.argv[1:]
zi = zipfile.ZipFile(src); n = 0
with zipfile.ZipFile(out, "w") as zo:
    for i in zi.infolist():
        if i.filename.startswith("META-INF/") and i.filename.split("/")[-1].split(".")[-1] in ("SF", "RSA", "EC", "DSA", "MF"): continue
        data = open(seed, "rb").read() if i.filename == "assets/flutter_assets/kernel_blob.bin" else zi.read(i)
        n += i.filename == "assets/flutter_assets/kernel_blob.bin"
        ni = zipfile.ZipInfo(i.filename, i.date_time); ni.compress_type = i.compress_type; ni.external_attr = i.external_attr
        zo.writestr(ni, data, compress_type=i.compress_type, compresslevel=1)
assert n == 1, "no kernel_blob.bin in " + src
print(f"repack: {time.perf_counter() - t:.2f} s, kernel {len(open(seed, 'rb').read())} bytes (was {zi.getinfo('assets/flutter_assets/kernel_blob.bin').file_size}, {'stored' if zi.getinfo('assets/flutter_assets/kernel_blob.bin').compress_type == 0 else 'deflated'})")
