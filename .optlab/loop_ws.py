#!/usr/bin/env python3
"""loop_ws.py OUT REPO: REPO's e2e/stock_dev_loop without its Android half, with an image, two fonts, a shader, a web app."""
import os, re, shutil, sys
out, repo = sys.argv[1:3]; src = f"{repo}/rules_flutter/e2e/stock_dev_loop"
shutil.rmtree(out, ignore_errors=True); shutil.copytree(src, out, ignore=shutil.ignore_patterns("android", "android_model.json", "MODULE.bazel.lock", "bazel-*"))
def edit(path, f):
    p = f"{out}/{path}"; s = open(p).read(); n = f(s); assert n != s, path; open(p, "w").write(n)
def module(s):
    s = s.replace('path = "../.."', f'path = "{repo}/rules_flutter"').replace('path = "../../../rules_dart"', f'path = "{repo}/rules_dart"')
    s = re.sub(r'bazel_dep\(name = "(rules_android_ndk|rules_kotlin|rules_java)".*\n', "", s)
    s = s[:s.index("# Pinned past")] + s[s.index("flutter = use_extension"):]
    s = s[:s.index("# The NDK C toolchain")]
    return s.replace('"flutter_toolchains")', '"flutter_toolchains", "flutter_web_sdk")')
edit("MODULE.bazel", module)
def build(s):
    s = re.sub(r'load\("@android_model.*\n|load\("@rules_flutter//flutter:android.bzl.*\n', "", s)
    a = s.index("# Android from the stock project"); s = s[:a] + s[s.index("# Linux desktop bundle"):]
    s = s.replace('load(\n    "@rules_flutter//flutter:linux.bzl"', 'load("@rules_flutter//flutter:web.bzl", "flutter_web_app")\nload(\n    "@rules_flutter//flutter:linux.bzl"', 1)
    s = s.replace('    main = "lib/main.dart",\n', '    main = "lib/main.dart",\n    pubspec_srcs = glob(["assets/**", "fonts/**", "shaders/**"]),\n', 1)
    s = s.replace('    main = "test/project_files_test.dart",\n', '    main = "test/project_files_test.dart",\n    pubspec_srcs = glob(["assets/**", "fonts/**", "shaders/**"]),\n', 1)
    deps = re.search(r'name = "app_flutter".*?(    deps = \[.*?\n    \],\n)', s, re.S)[1]
    return s + f'''
flutter_web_app(
    name = "web",
    package_name = "counter",
    srcs = glob(["lib/**/*.dart"]),
    pub_packages = "@deps//packages",
    pubspec_srcs = glob(["assets/**", "fonts/**", "shaders/**"]),
{deps})

flutter_web_app(
    name = "web_js",
    package_name = "counter",
    compiler = "dart2js",
    srcs = glob(["lib/**/*.dart"]),
    pub_packages = "@deps//packages",
    pubspec_srcs = glob(["assets/**", "fonts/**", "shaders/**"]),
{deps})

flutter_web_app(
    name = "web_js0",
    package_name = "counter",
    compiler = "dart2js",
    optimization_level_js = "0",
    srcs = glob(["lib/**/*.dart"]),
    pub_packages = "@deps//packages",
    pubspec_srcs = glob(["assets/**", "fonts/**", "shaders/**"]),
{deps})
'''
edit("BUILD.bazel", build)
edit("pubspec.yaml", lambda s: s.replace("  generate: true\n", "  generate: true\n  assets:\n    - assets/\n  shaders:\n    - shaders/wave.frag\n  fonts:\n    - family: Hello\n      fonts:\n        - asset: fonts/Hello.ttf\n", 1))
edit(".bazelrc", lambda s: s + "\ncommon --lockfile_mode=off\nbuild --disk_cache=\n")
for d in ("assets", "fonts", "shaders"): os.makedirs(f"{out}/{d}", exist_ok=True)
shutil.copy(f"{repo}/rules_flutter/e2e/hello_world/fonts/HelloSans-Regular.ttf", f"{out}/fonts/Hello.ttf")
for n in "ab": open(f"{out}/assets/{n}.txt", "w").write(f"asset {n}\n")
open(f"{out}/shaders/wave.frag", "w").write("#include <flutter/runtime_effect.glsl>\nuniform vec2 uSize;\nout vec4 fragColor;\nvoid main() {\n  vec2 uv = FlutterFragCoord().xy / uSize;\n  fragColor = vec4(uv, 0.50, 1.0);\n}\n")
shutil.copy(f"{src}/../../.bazelversion", f"{out}/.bazelversion")
compile(open(f"{out}/BUILD.bazel").read(), "BUILD.bazel", "exec")
