#!/usr/bin/env python3
"""extgen_ws.py W EXT: adds to the dev-parity workspace W a second Bazel module at EXT (`extgen`, a local_path_override) whose
dart_library `@extgen//:extgen` holds one source file and one GENERATED source (a genrule writes lib/gen.dart), as a shared
module with proto or builder output would. app_flutter depends on it; lib/diag.dart prints `ext=<genMark()>` in its rdf line.
Bazel compiles the generated file from bazel-out/.../bin/external/extgen+/lib/gen.dart; flutter_dev's package config points
the package at <output_base>/external/extgen+/, where only the source file exists."""
import os, sys
w, ext = sys.argv[1:3]
os.makedirs(f"{ext}/lib", exist_ok=True)
open(f"{ext}/MODULE.bazel", "w").write('module(name = "extgen", version = "0.0.0")\n\n'
    'bazel_dep(name = "ai_rules_dart", version = "0.45.1", repo_name = "rules_dart")\n')
open(f"{ext}/BUILD.bazel", "w").write('''load("@rules_dart//dart:defs.bzl", "dart_library")

genrule(
    name = "gen",
    outs = ["lib/gen.dart"],
    cmd = "echo \\"String genMark() => 'g0';\\" > $@",
)

dart_library(
    name = "extgen",
    package_name = "extgen",
    language_version = "3.8",
    srcs = [
        "lib/extgen.dart",
        ":gen",
    ],
    visibility = ["//visibility:public"],
)
''')
open(f"{ext}/lib/extgen.dart", "w").write("import 'gen.dart';\n\nString extMark() => 'ext=${genMark()}';\n")
def edit(path, f):
    p = f"{w}/{path}"; s = open(p).read(); n = f(s); assert n != s, path; open(p, "w").write(n)
edit("MODULE.bazel", lambda s: s + f'\nbazel_dep(name = "extgen", version = "0.0.0")\nlocal_path_override(\n    module_name = "extgen",\n    path = "{ext}",\n)\n')
def build(s):
    a = s.index('    name = "app_flutter",'); b = s.index("\n)\n", a)
    blk = s[a:b].replace('        "//packages/counter_lib",\n', '        "//packages/counter_lib",\n        "@extgen",\n', 1)
    assert "@extgen" in blk, "app_flutter deps"; return s[:a] + blk + s[b:]
edit("BUILD.bazel", build)
edit("lib/diag.dart", lambda s: s.replace("import 'package:flutter/services.dart';", "import 'package:extgen/extgen.dart';\nimport 'package:flutter/services.dart';", 1)
    .replace("'buildName=$_buildName asset=$flavorAsset a=$assetA';", "'buildName=$_buildName asset=$flavorAsset a=$assetA ${extMark()}';", 1))
print(open(f"{w}/lib/diag.dart").read()[:400])
