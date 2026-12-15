#!/usr/bin/env python3
"""wex_ws.py OUT REPO: REPO's e2e/web_example as a lab workspace, plus `lab_js`: the same app as `app_wasm` but with
dart2js (canvaskit), i.e. what plain `flutter build web` builds. `app_wasm` is what `flutter build web --wasm` builds."""
import shutil, sys
out, repo = sys.argv[1:3]; src = f"{repo}/rules_flutter/e2e/web_example"
shutil.rmtree(out, ignore_errors=True); shutil.copytree(src, out, ignore=shutil.ignore_patterns("MODULE.bazel.lock", "bazel-*"))
def edit(path, f):
    p = f"{out}/{path}"; s = open(p).read(); n = f(s); assert n != s, path; open(p, "w").write(n)
edit("MODULE.bazel", lambda s: s.replace('path = "../.."', f'path = "{repo}/rules_flutter"').replace('path = "../../../rules_dart"', f'path = "{repo}/rules_dart"'))
edit("BUILD.bazel", lambda s: s + '''
flutter_web_app(
    name = "lab_js",
    package_name = "web_example",
    compiler = "dart2js",
    pub_packages = "@deps//packages",
    pubspec_srcs = _PUBSPEC_SRCS,
    deps = [
        "@deps//:flutter",
    ],
)
''')
edit(".bazelrc", lambda s: s + "\ncommon --lockfile_mode=off\nbuild --disk_cache=\n")
compile(open(f"{out}/BUILD.bazel").read(), "BUILD.bazel", "exec")
