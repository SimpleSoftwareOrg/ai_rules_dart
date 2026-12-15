"""same.py NAME A.sha B.sha: compares two `sha256sum` lists by path and says which of "other digest" and "missing" it is."""
import os, sys
def read(p): return {l.split(None, 1)[1].strip(): l.split()[0] for l in open(p) if l.strip()}
n, a, b = sys.argv[1], read(sys.argv[2]), read(sys.argv[3]); both = a.keys() & b.keys(); bad = sorted(k for k in both if a[k] != b[k])
t = f"- {n} files in both {len(both)}, with another digest {len(bad)}, only in A {len(a.keys() - b.keys())}, only in B {len(b.keys() - a.keys())}"
print(t); [print("   differs:", k) for k in bad[:5]]; [print("   only in A:", k) for k in sorted(a.keys() - b.keys())[:3]]; [print("   only in B:", k) for k in sorted(b.keys() - a.keys())[:3]]
open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(t + "\n")
