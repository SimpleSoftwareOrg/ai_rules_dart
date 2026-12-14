"""edit.py FILE body|api: the bench's edits (tools/perf EditKind), from the file as generated each time."""
import os, random, shutil, sys
f, kind = sys.argv[1:3]; o = f + ".orig"
if not os.path.exists(o): shutil.copy(f, o)
s = open(o).read(); n = random.randrange(10**9)
if kind == "api": s += f"\nint benchApi{n}(int x) => x + {n};\n"
else:
    a = sys.argv[3] if len(sys.argv) > 3 else "int f(int x) {"; assert s.count(a) >= 1; i = s.index(a) + len(a); s = s[:i] + f"\n  final benchBody{n} = {n};\n  if (benchBody{n} < 0) return benchBody{n};" + s[i:]
open(f, "w").write(s)
