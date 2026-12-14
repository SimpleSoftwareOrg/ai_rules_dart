#!/usr/bin/env python3
"""gen.py OUT REPO [--packages N] [--files F] [--assets A]: a Flutter workspace against REPO's rules.

N flutter_library packages (pkgI depends on pkgI-1 and pkgI-2), F widget files each, one widget flutter_test per
package without a pubspec, an app (//app:app, with pubspec and A png assets) and a web app (//app:web)."""
import argparse, os, random, shutil, struct, zlib
p = argparse.ArgumentParser(); p.add_argument("out"); p.add_argument("repo")
p.add_argument("--packages", type=int, default=24); p.add_argument("--files", type=int, default=5); p.add_argument("--assets", type=int, default=20)
p.add_argument("--flutter", default="", help="3.50.1 or 3.44.8; default: the line the rules default to")
a = p.parse_args(); out = os.path.abspath(a.out); repo = os.path.abspath(a.repo)
def w(path, text):
    q = os.path.join(out, path); os.makedirs(os.path.dirname(q), exist_ok=True)
    open(q, "wb" if isinstance(text, bytes) else "w").write(text)
shutil.rmtree(out, ignore_errors=True); os.makedirs(out)
src = f"{repo}/rules_flutter/e2e/" + {"": "integration_web", "3.50.1": "other_line", "3.44.8": "oldest_line"}[a.flutter]
shutil.copy(f"{src}/pubspec.lock", f"{out}/pubspec.lock")
w("pubspec.yaml", open(f"{src}/pubspec.yaml").read().split("flutter:\n  uses-material")[0])
toolchain = f'flutter.toolchain(flutter_version = "{a.flutter}")\n' if a.flutter else ""
w("MODULE.bazel", f'''module(name = "lab")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
local_path_override(module_name = "ai_rules_flutter", path = "{repo}/rules_flutter")
local_path_override(module_name = "ai_rules_dart", path = "{repo}/rules_dart")
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
{toolchain}flutter.pub(name = "deps", lock = "//:pubspec.lock")
use_repo(flutter, "deps", "flutter_toolchains", "flutter_web_sdk")
register_toolchains("@flutter_toolchains//:all")
''')
w(".bazelversion", open(f"{repo}/rules_flutter/.bazelversion").read())
w(".bazelrc", "common --lockfile_mode=off\nbuild --disk_cache=\ntry-import %workspace%/.bazelrc.user\n")
w("BUILD.bazel", 'exports_files(["pubspec.lock"])\n')
for i in range(a.packages):
    d = [j for j in (i - 1, i - 2) if j >= 0]
    for f in range(a.files):
        w(f"packages/pkg{i}/lib/src/f{f}.dart", "import 'package:flutter/material.dart';\n" + "".join(f"import 'package:pkg{j}/pkg{j}.dart';\n" for j in d) + f'''
/// Widget {f} of pkg{i}.
class W{i}x{f} extends StatelessWidget {{
  /// Creates it.
  const W{i}x{f}({{super.key, this.value = 0}});
  /// The number shown.
  final int value;
  @override
  Widget build(BuildContext context) => Text('p{i} f{f}: $value ${{v{i}x{f}()}}');
}}

/// A value.
int v{i}x{f}() {{
  var t = {f + 1};
''' + "".join(f"  t += v{j}x0();\n" for j in d) + "  return t;\n}\n")
    w(f"packages/pkg{i}/lib/pkg{i}.dart", f"/// pkg{i}.\nlibrary;\n\n" + "".join(f"export 'src/f{f}.dart';\n" for f in range(a.files)))
    w(f"packages/pkg{i}/pubspec.yaml", f"name: pkg{i}\n")
    w(f"packages/pkg{i}/test/a_test.dart", f'''import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pkg{i}/pkg{i}.dart';

void main() {{
  testWidgets('renders', (tester) async {{
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: W{i}x0(value: 1))));
    expect(find.byType(W{i}x0), findsOneWidget);
    expect(v{i}x0(), greaterThan(0));
  }});
}}
''')
    dl = "".join(f'        "//packages/pkg{j}",\n' for j in d)
    w(f"packages/pkg{i}/BUILD.bazel", f'''load("@rules_flutter//flutter:defs.bzl", "flutter_library", "flutter_test")

flutter_library(
    name = "pkg{i}",
    srcs = glob(["lib/**/*.dart"]),
    data = ["pubspec.yaml"],
    package_name = "pkg{i}",
    visibility = ["//visibility:public"],
    deps = [
{dl}        "@deps//:flutter",
    ],
)

flutter_test(
    name = "a_test",
    size = "small",
    main = "test/a_test.dart",
    package_name = "pkg{i}",
    deps = [
        ":pkg{i}",
        "@deps//:flutter",
        "@deps//:flutter_test",
    ],
)
''')
def png(n):
    c = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    raw = b"".join(b"\0" + random.Random(n).randbytes(256 * 3) for _ in range(64))
    return b"\x89PNG\r\n\x1a\n" + c(b"IHDR", struct.pack(">IIBBBBB", 256, 64, 8, 2, 0, 0, 0)) + c(b"IDAT", zlib.compress(raw)) + c(b"IEND", b"")
for k in range(a.assets): w(f"app/assets/i{k}.png", png(k))
last = a.packages - 1
w("app/pubspec.yaml", "name: app\nversion: 1.0.0+1\nenvironment:\n  sdk: ^3.12.0\ndependencies:\n  flutter:\n    sdk: flutter\nflutter:\n  uses-material-design: true\n" + ("  assets:\n    - assets/\n" if a.assets else ""))
w("app/lib/main.dart", f'''import 'package:flutter/material.dart';
import 'package:pkg{last}/pkg{last}.dart';

void main() {{
  runApp(const MaterialApp(home: Scaffold(body: Column(children: [Icon(Icons.add), W{last}x0(value: 1)]))));
}}
''')
w("app/web/index.html", open(f"{repo}/rules_flutter/e2e/web_example/web/index.html").read())
common = f'''    main = "lib/main.dart",
    package_name = "app",
    pubspec = "pubspec.yaml",
    pubspec_srcs = glob(["assets/**"{{web}}]),
    deps = [
        "//packages/pkg{last}",
        "@deps//:flutter",
    ],
)
'''
w("app/BUILD.bazel", '''load("@rules_flutter//flutter:defs.bzl", "flutter_application")
load("@rules_flutter//flutter:web.bzl", "flutter_web_bundle")

flutter_application(
    name = "app",
''' + common.replace("{web}", "") + '''
flutter_web_bundle(
    name = "web",
''' + common.replace("{web}", ', "web/**"'))
