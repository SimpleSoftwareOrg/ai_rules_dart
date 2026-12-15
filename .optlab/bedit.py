"""The edits of the bench harness (workspace.dart): bedit.py WORKSPACE body|api|none, always from the generated text."""
import os, sys, time
ws, kind = sys.argv[1:]; p = f"{ws}/l0/p0_0/lib/x.dart"; o = ws + ".x.orig"
if not os.path.exists(o): open(o, "w").write(open(p).read())
s = open(o).read(); n = time.time_ns() // 1000; a = "int f(int x) {"
assert a in s
if kind == "body": s = s.replace(a, f"{a}\n  // ignore: unused_local_variable\n  final benchEdit = {n};", 1)
if kind == "api": s += f"/// Bench API edit.\nint benchApi([int a = {n}]) => a;\n"
open(p, "w").write(s)
