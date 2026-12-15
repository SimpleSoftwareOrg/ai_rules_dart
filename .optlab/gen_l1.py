#!/usr/bin/env python3
"""Layered Dart workspace, the shape of tools/perf `generate` (20 wide, fan-in 3), with files per library, tests and fakes.

gen.py OUT RULES_DART --layers N [--files K] [--tests T] [--identity] [--fakes F] [--bin]
  --identity: each test states the package of the library beside it, as the dart_test macro does in a pub project.
  --fakes F: F libraries that depend on package:test and on product libraries (test support)."""
import argparse, os, shutil
p = argparse.ArgumentParser(); p.add_argument("out"); p.add_argument("rules")
p.add_argument("--layers", type=int, default=25); p.add_argument("--files", type=int, default=1); p.add_argument("--tests", type=int, default=0)
p.add_argument("--identity", action="store_true"); p.add_argument("--options", action="store_true"); p.add_argument("--baseline", action="store_true"); p.add_argument("--fakes", type=int, default=0); p.add_argument("--bin", action="store_true"); p.add_argument("--pkg-options", action="store_true")
o = p.parse_args(); W = 20
def w(rel, t):
    f = os.path.join(o.out, rel); os.makedirs(os.path.dirname(f) or ".", exist_ok=True); open(f, "w").write(t)
def deps(l, i): return [] if l == 0 else [(l - 1, (i + k * (W // 3 + 1)) % W) for k in range(3)]
hub = o.tests or o.fakes
w("MODULE.bazel", f'''module(name = "bench_graph")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_dart", path = "{o.rules}")
dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")
use_repo(dart, "dart_toolchains")
register_toolchains("@dart_toolchains//:all")
''' + ('''pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "pub_deps", lock = "//:pubspec.lock")
use_repo(pub, "pub_deps")
''' if hub else ""))
w(".bazelversion", open(os.path.join(o.rules, ".bazelversion")).read()); w(".bazelrc", f"import {o.rules}/dart/consumer.bazelrc\n" + ("common --@rules_dart//dart:analysis_config=//:analysis_config\n" if o.options else ""))
root = 'exports_files(["pubspec.lock"])\n' if hub else ""
if o.options:  # as tools/perf generate writes it, with a baseline file when asked
    w("analysis_options.yaml", "analyzer:\n  errors: {}\n")
    if o.baseline: w("analysis_baseline.json", "{}\n")
    root += 'load("@rules_dart//dart:defs.bzl", "dart_analysis_config", "dart_analysis_options")\n' + 'dart_analysis_config(name = "analysis_config", options = [":options"' + "".join(f', "//l{l}/p{l}_{i}:options"' for l in range(o.layers) for i in range(W) if o.pkg_options) + ']' + (', baseline = "analysis_baseline.json"' if o.baseline else "") + ')\ndart_analysis_options(name = "options", src = "analysis_options.yaml")\n'
w("BUILD.bazel", root)
if hub: shutil.copy(os.path.join(os.path.dirname(__file__), "pubspec.lock"), os.path.join(o.out, "pubspec.lock"))
tests = {}
POPT = 'load("@rules_dart//dart:defs.bzl", "dart_analysis_options", "dart_library", "dart_test")\ndart_analysis_options(name = "options", src = "analysis_options.yaml", visibility = ["//visibility:public"])\n'
for t in range(o.tests): tests.setdefault(((t // W) * max(1, o.layers * W // max(1, o.tests)) % o.layers, t % W), []).append(t)
for l in range(o.layers):
    for i in range(W):
        n = f"p{l}_{i}"; d = f"l{l}/{n}"; ds = deps(l, i)
        s = "".join(f"import 'package:p{a}_{b}/x.dart' as p{a}_{b};\n" for a, b in ds)
        s += "".join(f"import 'src/f{k}.dart';\n" for k in range(1, o.files))
        s += f"\nclass Model{l}x{i} {{\n  const Model{l}x{i}(this.id);\n  final int id;\n}}\n\nfinal _memo = <int, int>{{}};\n\nint f(int x) {{\n  final known = _memo[x];\n  if (known != null) return known;\n  var acc = Model{l}x{i}({i}).id + x;\n"
        s += "".join(f"  acc += p{a}_{b}.f(x);\n" for a, b in ds) + "".join(f"  acc += g{k}(x);\n" for k in range(1, o.files)) + "  return _memo[x] = acc;\n}\n"
        w(f"{d}/lib/x.dart", s.lstrip("\n"))
        for k in range(1, o.files): w(f"{d}/lib/src/f{k}.dart", f"int g{k}(int x) => x + {k};\n")
        if o.pkg_options:  # a package's own options including the repository's, as in a monorepo
            w(f"{d}/analysis_options.yaml", "include: ../../analysis_options.yaml\n")
        b = POPT if o.pkg_options else 'load("@rules_dart//dart:defs.bzl", "dart_library", "dart_test")\n'
        b += f'dart_library(name = "{n}", srcs = glob(["lib/**/*.dart"]), package_name = "{n}", language_version = "3.11", visibility = ["//visibility:public"], deps = [{", ".join(chr(34) + f"//l{a}/p{a}_{c}" + chr(34) for a, c in ds)}])\n'
        for t in tests.get((l, i), []):
            w(f"{d}/test/t{t}_test.dart", f"import 'package:{n}/x.dart' as d;\nimport 'package:test/test.dart';\n\nvoid main() {{\n  test('f', () {{\n    expect(d.f(1), isNonZero);\n  }});\n}}\n")
            idn = f'package_name = "{n}", language_version = "3.11", ' if o.identity else ""
            b += f'dart_test(name = "t{t}_test", main = "test/t{t}_test.dart", {idn}deps = [":{n}", "@pub_deps//:test"])\n'
        w(f"{d}/BUILD.bazel", b)
for k in range(o.fakes):
    l, i = o.layers - 1, k % W; n = f"fake{k}"
    w(f"fakes/{n}/lib/x.dart", f"import 'package:p{l}_{i}/x.dart' as p;\nimport 'package:test/test.dart';\n\nvoid check{k}() => expect(p.f(1), isNonZero);\n")
    w(f"fakes/{n}/BUILD.bazel", f'load("@rules_dart//dart:defs.bzl", "dart_library")\ndart_library(name = "{n}", srcs = ["lib/x.dart"], package_name = "{n}", language_version = "3.11", visibility = ["//visibility:public"], deps = ["//l{l}/p{l}_{i}", "@pub_deps//:test"])\n')
if o.bin:
    t = o.layers - 1
    w("bin/main.dart", "".join(f"import 'package:p{t}_{i}/x.dart' as p{t}_{i};\n" for i in range(W)) + "\nvoid main() {\n  var sum = 0;\n" + "".join(f"  sum += p{t}_{i}.f(1);\n" for i in range(W)) + "  print('$sum');\n}\n")
    ds = ", ".join(f'"//l{t}/p{t}_{i}"' for i in range(W))
    w("bin/BUILD.bazel", f'load("@rules_dart//dart:defs.bzl", "dart_binary")\ndart_binary(name = "kernel", main = "main.dart", compile_mode = "kernel", deps = [{ds}])\ndart_binary(name = "exe", main = "main.dart", deps = [{ds}])\n')
