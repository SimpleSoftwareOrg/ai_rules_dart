#!/usr/bin/env python3
"""ol_ws.py OUT RULES_REPO: e2e/oldest_line (Flutter 3.44.8) of RULES_REPO without its Android half, pointing at that repo's
rules: what `bazel build -c opt //:web` needs, without an Android SDK or NDK."""
import re, shutil, sys
out, repo = sys.argv[1:3]; src = f"{repo}/rules_flutter/e2e/oldest_line"
shutil.rmtree(out, ignore_errors=True); shutil.copytree(src, out, ignore=shutil.ignore_patterns("android", "android_model.json", "MODULE.bazel.lock", "bazel-*"))
def edit(path, f):
    p = f"{out}/{path}"; s = open(p).read(); n = f(s); assert n != s, path; open(p, "w").write(n)
def module(s):
    s = s.replace('path = "../.."', f'path = "{repo}/rules_flutter"').replace('path = "../../../rules_dart"', f'path = "{repo}/rules_dart"')
    s = re.sub(r'bazel_dep\(name = "(rules_android_ndk|rules_kotlin)".*\n', "", s)
    s = re.sub(r"archive_override\(\n    module_name = \"rules_android_ndk\".*?\n\)\n", "", s, flags=re.S)
    return s[:s.index("android_ndk_repository_extension")]
edit("MODULE.bazel", module)
def build(s):
    s = re.sub(r'load\("@android_model.*\n|load\("@rules_flutter//flutter:android.bzl.*\n', "", s)
    s = s[:s.index("# `bazel run //:android_pin`")] + s[s.index("# The Linux bundle"):]
    return s[:s.index("# Opens the release web build")] + s[s.index("dart_analysis_options("):]
edit("BUILD.bazel", build)
edit(".bazelrc", lambda s: s + "\ncommon --lockfile_mode=off\nbuild --disk_cache=\n")
compile(open(f"{out}/BUILD.bazel").read(), "BUILD.bazel", "exec")
