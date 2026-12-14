#!/usr/bin/env python3
"""scale.py OUT REPO [--core N --mid N --leaf N --tests N]: a layered app over gen.py's workspace: core packages every mid one uses some of,
mid packages the features use, feature packages nobody uses, five widget files each; N widget tests a package (no pubspec)."""
import argparse, os, random, subprocess, sys
p = argparse.ArgumentParser(); p.add_argument("out"); p.add_argument("repo")
for k, d in (("core", 10), ("mid", 60), ("leaf", 230), ("tests", 1)): p.add_argument("--" + k, type=int, default=d)
a = p.parse_args(); out = os.path.abspath(a.out); rnd = random.Random(7)
subprocess.run([sys.executable, os.path.dirname(os.path.abspath(__file__)) + "/gen.py", out, a.repo, "--packages", "1"], check=True)
def w(path, text):
    q = os.path.join(out, path); os.makedirs(os.path.dirname(q), exist_ok=True); open(q, "w").write(text)
core = [f"core{i}" for i in range(a.core)]; mid = [f"mid{i}" for i in range(a.mid)]; leaf = [f"leaf{i}" for i in range(a.leaf)]
for n in core + mid + leaf:
    i = int("".join(c for c in n if c.isdigit()))
    d = core[:i][-2:] if n in core else (rnd.sample(core, min(3, len(core))) + mid[:i][-1:] if n in mid else rnd.sample(mid, min(3, len(mid))) + rnd.sample(core, 1))
    for f in range(5):
        w(f"packages/{n}/lib/src/f{f}.dart", "import 'package:flutter/material.dart';\n" + "".join(f"import 'package:{j}/{j}.dart';\n" for j in d) + f'''
class W{n}x{f} extends StatelessWidget {{
  const W{n}x{f}({{super.key, this.value = 0}});
  final int value;
  @override
  Widget build(BuildContext context) => Text('{n} f{f}: $value ${{v{n}x{f}()}}');
}}

int v{n}x{f}() {{
  var t = {f + 1};
''' + "".join(f"  t += v{j}x{f}();\n" for j in d) + "  return t;\n}\n")
    w(f"packages/{n}/lib/{n}.dart", "library;\n\n" + "".join(f"export 'src/f{f}.dart';\n" for f in range(5)))
    w(f"packages/{n}/pubspec.yaml", f"name: {n}\n")
    build = f'''load("@rules_flutter//flutter:defs.bzl", "flutter_library", "flutter_test")

flutter_library(
    name = "{n}",
    srcs = glob(["lib/**/*.dart"]),
    data = ["pubspec.yaml"],
    package_name = "{n}",
    visibility = ["//visibility:public"],
    deps = [{", ".join(f'"//packages/{j}"' for j in d)}, "@deps//:flutter"],
)
'''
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
    package_name = "{n}",
    deps = [":{n}", "@deps//:flutter", "@deps//:flutter_test"],
)
'''
    w(f"packages/{n}/BUILD.bazel", build.replace("[, ", "["))
