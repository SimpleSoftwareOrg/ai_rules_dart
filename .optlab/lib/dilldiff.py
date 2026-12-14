"""Why two kernels (and the ELF libraries made from them) differ: sizes, number of differing bytes, printable strings only one has."""
import glob, re, subprocess, sys
def s(b): return set(re.findall(rb"[\x20-\x7e]{6,}", b))
for a, b in zip(sys.argv[1::2], sys.argv[2::2]):
    x, y = open(a, "rb").read(), open(b, "rb").read(); print(f"{a}\n{b}\n  {len(x)} and {len(y)} bytes", f"{sum(p != q for p, q in zip(x, y))} bytes differ" if len(x) == len(y) else "")
    for n, d in (("only A", s(x) - s(y)), ("only B", s(y) - s(x))): print(f"  {n}: {len(d)} strings", [t[:160].decode() for t in sorted(d)[:8]])
    if a.endswith(".so"):
        for t in ("-n", "-SW"): print(subprocess.run(f"diff <(readelf {t} {a}) <(readelf {t} {b}) | head -8", shell=True, executable="/bin/bash", capture_output=True, text=True).stdout)
