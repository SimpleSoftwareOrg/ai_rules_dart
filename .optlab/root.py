#!/usr/bin/env python3
"""root.py DIR LIBS RULES: a workspace with one binary over the top layer of the generated module LIBS, which is then an external repository."""
import os, sys
d, libs, rules = sys.argv[1:]; os.makedirs(d, exist_ok=True); m = open(libs + "/MODULE.bazel").read()
top = max(int(n[1:]) for n in os.listdir(libs) if n[0] == "l" and n[1:].isdigit())
def w(n, t): open(os.path.join(d, n), "w").write(t)
w("MODULE.bazel", m.replace('module(name = "bench_graph")', 'module(name = "app")') + f'bazel_dep(name = "bench_graph")\nlocal_path_override(module_name = "bench_graph", path = "{libs}")\n')
for n in (".bazelversion", ".bazelrc"): w(n, open(os.path.join(libs, n)).read())
w("main.dart", "".join(f"import 'package:p{top}_{i}/x.dart' as p{i};\n" for i in range(20)) + "\nvoid main() {\n  var sum = 0;\n" + "".join(f"  sum += p{i}.f(1);\n" for i in range(20)) + "  print('$sum');\n}\n")
w("BUILD.bazel", 'load("@rules_dart//dart:defs.bzl", "dart_binary")\ndart_binary(name = "kernel", main = "main.dart", compile_mode = "kernel", deps = [' + ", ".join(f'"@bench_graph//l{top}/p{top}_{i}"' for i in range(20)) + "])\n")
