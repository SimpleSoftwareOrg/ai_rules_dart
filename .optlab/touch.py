#!/usr/bin/env python3
"""touch.py WORKSPACE: one more private function in every library's lib/x.dart: new bytes, the same outlines."""
import glob, random, sys
for p in glob.glob(sys.argv[1] + "/l*/*/lib/x.dart"): open(p, "a").write(f"\nint _t{random.getrandbits(40)}(int x) => x;\n")
