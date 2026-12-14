"""toggle.py WORKSPACE: the leaf gains the package //extra/ex0 (itself on //extra/ex1) in its BUILD file, or loses it again."""
import os, sys
w = sys.argv[1]; f = w + "/l0/p0_0/BUILD.bazel"; s = open(f).read(); a, b = "deps = [", 'deps = ["//extra/ex0", '
for n, d in (("ex0", ["//extra/ex1"]), ("ex1", [])):
    p = f"{w}/extra/{n}"
    if os.path.exists(p): continue
    os.makedirs(p + "/lib"); open(p + "/lib/x.dart", "w").write(("import 'package:ex1/x.dart' as ex1;\n\n" if d else "") + f"int {n}(int x) => {'ex1.ex1(x)' if d else 'x'} + 2;\n")
    open(p + "/BUILD.bazel", "w").write(f'load("@rules_dart//dart:defs.bzl", "dart_library")\ndart_library(name = "{n}", srcs = ["lib/x.dart"], package_name = "{n}", language_version = "3.11", visibility = ["//visibility:public"], deps = {d})\n'.replace("'", '"'))
assert a in s; open(f, "w").write(s.replace(b, a, 1) if b in s else s.replace(a, b, 1))
