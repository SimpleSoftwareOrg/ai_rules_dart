"""dexdiff.py REF.dex NAME=DEX_OR_DIR ...: each candidate against REF (stock's extra dex): sha256, size, byte identity, the
first differing offset, D8 markers, class sets. A directory stands for its classes*.dex (one expected)."""
import glob, hashlib, os, re, sys

# dexcls.py runs its main() on import: take only its parser (everything before `def platform`)
exec(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "dexcls.py")).read().split("def platform")[0])


def markers(b):
    return [m.group().decode() for m in re.finditer(rb"~~[A-Z0-9]+\{[^}]*\}", b)]


def main():
    ref = open(sys.argv[1], "rb").read()
    rc = set(dex_classes(ref))
    print(f"REF {sys.argv[1]}: {len(ref)} B, sha256 {hashlib.sha256(ref).hexdigest()}, {len(rc)} classes, {markers(ref)}")
    for arg in sys.argv[2:]:
        name, path = arg.split("=", 1)
        files = sorted(glob.glob(os.path.join(path, "*.dex"))) if os.path.isdir(path) else [path]
        if not files:
            print(f"{name}: no dex in {path}"); continue
        print(f"{name}: {len(files)} dex file(s): {[os.path.basename(f) for f in files]}")
        for f in files:
            b = open(f, "rb").read()
            c = set(dex_classes(b))
            same = b == ref
            first = next((i for i in range(min(len(b), len(ref))) if b[i] != ref[i]), None)
            print(f"  {os.path.basename(f)}: {len(b)} B, sha256 {hashlib.sha256(b).hexdigest()}, {len(c)} classes,"
                  f" BYTE-IDENTICAL={same}" + ("" if same else f", first difference at offset {first}"))
            print(f"    markers {markers(b)}")
            print(f"    classes only here {len(c - rc)} {sorted(c - rc)[:5]}; only in REF {len(rc - c)} {sorted(rc - c)[:5]}")


main()
