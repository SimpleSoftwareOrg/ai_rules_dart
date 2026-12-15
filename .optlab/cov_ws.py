#!/usr/bin/env python3
"""cov_ws.py W DW REPO: adds the coverage fixture (.optlab/cov/flutter) to the Flutter workspace W (made by loop_ws.py) and
builds the Dart workspace DW from REPO's rules_dart/e2e/dart_test_pkg (its MODULE and pubspec.lock) with .optlab/cov/dart."""
import os, re, shutil, sys
w, dw, repo = sys.argv[1:4]; here = os.path.dirname(os.path.abspath(__file__)) + "/cov"
def tree(src, dst):
    for root, _, files in os.walk(src):
        for f in files:
            if f == "BUILD.add": continue
            rel = os.path.relpath(os.path.join(root, f), src); os.makedirs(os.path.dirname(f"{dst}/{rel}"), exist_ok=True)
            shutil.copy(os.path.join(root, f), f"{dst}/{rel}")
tree(f"{here}/flutter", w)
b = open(f"{w}/BUILD.bazel").read()
b = b.replace('load("@rules_flutter//flutter:defs.bzl", "flutter_application", "flutter_test")',
              'load("@rules_flutter//flutter:defs.bzl", "flutter_application", "flutter_library", "flutter_test")', 1)
assert "flutter_library" in b
b += open(f"{here}/flutter/BUILD.add").read(); open(f"{w}/BUILD.bazel", "w").write(b); compile(b, "BUILD.bazel", "exec")
src = f"{repo}/rules_dart/e2e/dart_test_pkg"
shutil.rmtree(dw, ignore_errors=True); os.makedirs(dw)
shutil.copy(f"{src}/pubspec.lock", f"{dw}/pubspec.lock")
m = open(f"{src}/MODULE.bazel").read().replace('path = "../.."', f'path = "{repo}/rules_dart"')
m = m[:m.index("# The lint ruleset")] + 'use_repo(pub, "pub_deps")\n'
m = m.replace('module(name = "dart_test_pkg_e2e")', 'module(name = "covdart_lab")')
open(f"{dw}/MODULE.bazel", "w").write(m)
open(f"{dw}/.bazelrc", "w").write("common --lockfile_mode=off\n")
shutil.copy(f"{repo}/rules_dart/.bazelversion", f"{dw}/.bazelversion")
tree(f"{here}/dart", dw)
print(open(f"{dw}/MODULE.bazel").read())
