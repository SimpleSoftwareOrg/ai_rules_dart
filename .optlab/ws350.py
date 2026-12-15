#!/usr/bin/env python3
"""ws350.py OUT REPO: wex_ws.py's workspace (web_example + lab_js) on Flutter 3.50.1, with an app that prints one
`rdf-mark` line on start: the program it runs (wasm, CanvasKit or skwasm) and every value the stock tool's reserved defines
give the framework (`FlutterVersion.*`, `appBuildName`, `appBuildNumber`, `appFlavor`). The pubspec gets `version: 1.2.3+45`
and `flutter_test`; `version_test` prints the same line under `bazel test`; `lab_native` is the app as a native
flutter_application. The lock is NOT written here: run `flutter pub get` (3.50.1) in OUT afterwards."""
import shutil, subprocess, sys
out, repo = sys.argv[1:3]
subprocess.run([sys.executable, __file__.replace("ws350.py", "wex_ws.py"), out, repo], check=True)
def edit(path, f):
    p = f"{out}/{path}"; s = open(p).read(); n = f(s); assert n != s, path; open(p, "w").write(n)
edit("MODULE.bazel", lambda s: s.replace('flutter.pub(', 'flutter.toolchain(flutter_version = "3.50.1")\nflutter.pub(', 1))
edit("pubspec.yaml", lambda s: s.replace("publish_to: none\n", "publish_to: none\nversion: 1.2.3+45\n", 1)
     .replace("dev_dependencies:\n", "dev_dependencies:\n  flutter_test:\n    sdk: flutter\n", 1))
edit(".bazelrc", lambda s: "\n".join(l for l in s.split("\n") if not l.startswith(("test --aspects", "test --output_groups"))))
MARK = """
// ignore: public_member_api_docs
String rdfMark() =>
    'rdf-mark wasm=$kIsWasm web=$kIsWeb'
    ' ck=${kIsWeb && isCanvasKit} skwasm=${kIsWeb && isSkwasm}'
    ' v=${FlutterVersion.version} ch=${FlutterVersion.channel}'
    ' git=${FlutterVersion.gitUrl} fw=${FlutterVersion.frameworkRevision}'
    ' en=${FlutterVersion.engineRevision} dart=${FlutterVersion.dartVersion}'
    ' name=$appBuildName num=$appBuildNumber flavor=$appFlavor';
"""
edit("lib/main.dart", lambda s: s.replace("import 'package:flutter/material.dart';\n",
     "import 'package:flutter/foundation.dart';\nimport 'package:flutter/material.dart';\nimport 'package:flutter/services.dart';\n", 1)
     .replace("void main() {\n", "void main() {\n  // ignore: avoid_print\n  print(rdfMark());\n", 1) + MARK)
open(f"{out}/test/version_test.dart", "w").write("""import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('prints the reserved defines', () {
    // ignore: avoid_print
    print(rdfMark());
  });
}
""" + MARK)
edit("BUILD.bazel", lambda s: s.replace('load("@rules_flutter//flutter:defs.bzl", "flutter_library")',
     'load("@rules_flutter//flutter:defs.bzl", "flutter_application", "flutter_library", "flutter_test")', 1) + '''
flutter_test(
    name = "version_test",
    package_name = "web_example",
    main = "test/version_test.dart",
    pubspec = "pubspec.yaml",
    pubspec_srcs = _PUBSPEC_SRCS,
    deps = [
        "@deps//:flutter",
        "@deps//:flutter_test",
    ],
)

flutter_library(
    name = "lab_lib",
    package_name = "web_example",
    srcs = ["lib/main.dart"],
    deps = ["@deps//:flutter"],
)

flutter_application(
    name = "lab_native",
    package_name = "web_example",
    main = "lib/main.dart",
    pubspec_srcs = _PUBSPEC_SRCS,
    deps = [":lab_lib"],
)
''')
compile(open(f"{out}/BUILD.bazel").read(), "BUILD.bazel", "exec")
print(open(f"{out}/lib/main.dart").read()[:900])
