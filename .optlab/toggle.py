"""toggle.py WORKSPACE: the leaf gains a package in its BUILD file, or loses it again."""
import sys
f = sys.argv[1] + "/l0/p0_0/BUILD.bazel"; s = open(f).read(); a, b = "deps = []", 'deps = ["//extra/ex0"]'; assert a in s or b in s
open(f, "w").write(s.replace(a, b) if a in s else s.replace(b, a))
