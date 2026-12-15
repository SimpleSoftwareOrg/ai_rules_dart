#!/usr/bin/env python3
"""scale.py OUT REPO [--core N --mid N --leaf N --tests N] [--define K=V --reader PKG] [--env-keys]: a layered app over gen.py's
workspace: core packages every mid one uses some of, mid packages the features use, feature packages nobody uses, five widget
files each; N widget tests a package (no pubspec). --define: every test's `defines` holds K=V; --reader: that package's code
reads K; --env-keys: each library states `env_keys`, as Gazelle or a project scan would write them (the keys its own code and
its closure read, plus the Flutter hub's)."""
import argparse, json, os, random, subprocess, sys
p = argparse.ArgumentParser(); p.add_argument("out"); p.add_argument("repo")
for k, d in (("core", 10), ("mid", 60), ("leaf", 230), ("tests", 1)): p.add_argument("--" + k, type=int, default=d)
p.add_argument("--define", default=""); p.add_argument("--reader", default=""); p.add_argument("--env-keys", action="store_true")
p.add_argument("--test-env-keys", action="store_true"); p.add_argument("--dart", type=int, default=0); p.add_argument("--dart-reader", type=int, default=15)
a = p.parse_args(); out = os.path.abspath(a.out); rnd = random.Random(7)
subprocess.run([sys.executable, os.path.dirname(os.path.abspath(__file__)) + "/gen.py", out, a.repo, "--packages", "1"], check=True)
def w(path, text):
    q = os.path.join(out, path); os.makedirs(os.path.dirname(q), exist_ok=True); open(q, "w").write(text)
HUB_KEYS = ["FLUTTER_APP_FLAVOR", "FLUTTER_BUILD_NAME", "FLUTTER_BUILD_NUMBER", "FLUTTER_CHANNEL", "FLUTTER_DART_VERSION", "FLUTTER_ENABLED_FEATURE_FLAGS",
            "FLUTTER_ENGINE_REVISION", "FLUTTER_FRAMEWORK_REVISION", "FLUTTER_GIT_URL", "FLUTTER_VERSION", "flutter.dart_plugin_registrant",
            "flutter.memory_allocations", "flutter.inspector.structuredErrors", "flutter.benchmarks.force_disable_snapshot"]
KEY = a.define.partition("=")[0]; keys = {}; readers = []
core = [f"core{i}" for i in range(a.core)]; mid = [f"mid{i}" for i in range(a.mid)]; leaf = [f"leaf{i}" for i in range(a.leaf)]
for n in core + mid + leaf:
    i = int("".join(c for c in n if c.isdigit()))
    d = core[:i][-2:] if n in core else (rnd.sample(core, min(3, len(core))) + mid[:i][-1:] if n in mid else rnd.sample(mid, min(3, len(mid))) + rnd.sample(core, 1))
    own = {KEY} if (n == a.reader and KEY) else set()
    keys[n] = sorted(set(HUB_KEYS).union(own, *(keys[j] for j in d)))
    if KEY and KEY in keys[n]: readers.append(n)
    for f in range(5):
        reads = "  t += const String.fromEnvironment('%s').length;\n" % KEY if (own and f == 0) else ""
        w(f"packages/{n}/lib/src/f{f}.dart", "import 'package:flutter/material.dart';\n" + "".join(f"import 'package:{j}/{j}.dart';\n" for j in d) + f'''
class W{n}x{f} extends StatelessWidget {{
  const W{n}x{f}({{super.key, this.value = 0}});
  final int value;
  @override
  Widget build(BuildContext context) => Text('{n} f{f}: $value ${{v{n}x{f}()}}');
}}

int v{n}x{f}() {{
  var t = {f + 1};
''' + reads + "".join(f"  t += v{j}x{f}();\n" for j in d) + "  return t;\n}\n")
    w(f"packages/{n}/lib/{n}.dart", "library;\n\n" + "".join(f"export 'src/f{f}.dart';\n" for f in range(5)))
    w(f"packages/{n}/pubspec.yaml", f"name: {n}\n")
    env = ("    env_keys = %s,\n" % json.dumps(keys[n])) if a.env_keys else ""
    build = f'''load("@rules_flutter//flutter:defs.bzl", "flutter_library", "flutter_test")

flutter_library(
    name = "{n}",
    srcs = glob(["lib/**/*.dart"]),
    data = ["pubspec.yaml"],
    package_name = "{n}",
    visibility = ["//visibility:public"],
    deps = [{", ".join(f'"//packages/{j}"' for j in d)}, "@deps//:flutter"],
{env})
'''
    defines = ("    defines = [%s],\n" % json.dumps(a.define)) if a.define else ""
    if a.test_env_keys: defines += "    env_keys = %s,\n" % json.dumps(keys[n])
    for t in range(a.tests):
        w(f"packages/{n}/test/t{t}_test.dart", f'''import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:{n}/{n}.dart';

void main() {{
  testWidgets('renders', (tester) async {{
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: W{n}x{t % 5}(value: 1))));
    expect(find.byType(W{n}x{t % 5}), findsOneWidget);
  }});
}}
''')
        build += f'''
flutter_test(
    name = "t{t}_test",
    size = "small",
    main = "test/t{t}_test.dart",
{defines}    package_name = "{n}",
    deps = [":{n}", "@deps//:flutter", "@deps//:flutter_test"],
)
'''
    w(f"packages/{n}/BUILD.bazel", build.replace("[, ", "["))
# --dart N: a chain of N pure-Dart packages (dK uses dK-1), dK of --dart-reader reads KEY; a plain dart_test each with the define
dkeys = []
for k in range(a.dart):
    own = KEY and k == a.dart_reader
    dkeys.append(sorted(set(([KEY] if own else []) + (dkeys[k - 1] if k else []))))
    reads = "  t += const String.fromEnvironment('%s').length;\n" % KEY if own else ""
    dep = f"import 'package:d{k - 1}/d{k - 1}.dart';\n" if k else ""
    w(f"dart/d{k}/lib/d{k}.dart", dep + f"int vd{k}() {{\n  var t = {k + 1};\n" + reads + (f"  t += vd{k - 1}();\n" if k else "") + "  return t;\n}\n")
    w(f"dart/d{k}/test/t_test.dart", f"import 'package:d{k}/d{k}.dart';\n\nvoid main() {{\n  if (vd{k}() <= 0) throw StateError('vd{k}');\n}}\n")
    lenv = ("    env_keys = %s,\n" % json.dumps(dkeys[k])) if a.env_keys else ""
    tenv = ("    env_keys = %s,\n" % json.dumps(dkeys[k])) if a.test_env_keys else ""
    tdef = ("    defines = [%s],\n" % json.dumps(a.define)) if a.define else ""
    w(f"dart/d{k}/BUILD.bazel", f'''load("@rules_dart//dart:defs.bzl", "dart_library", "dart_test")

dart_library(
    name = "d{k}",
    srcs = ["lib/d{k}.dart"],
    package_name = "d{k}",
    visibility = ["//visibility:public"],
    deps = [{'"//dart/d%d"' % (k - 1) if k else ""}],
{lenv})

dart_test(
    name = "t_test",
    size = "small",
    main = "test/t_test.dart",
{tdef}{tenv}    deps = [":d{k}"],
)
''')
if KEY: print(f"{len(readers)} of {len(keys)} libraries have {KEY} in their closure (the reader {a.reader} and the ones above it)")
