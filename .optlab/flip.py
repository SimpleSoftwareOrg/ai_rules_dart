#!/usr/bin/env python3
"""flip.py WORKSPACE: gives the leaf library l0/p0_0 one more public function nobody calls, or takes it away again."""
import sys
p = sys.argv[1] + "/l0/p0_0/lib/x.dart"; a = "\nint added(int x) => x;\n"; s = open(p).read()
open(p, "w").write(s[: -len(a)] if s.endswith(a) else s + a)
