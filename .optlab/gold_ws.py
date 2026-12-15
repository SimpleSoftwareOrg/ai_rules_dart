#!/usr/bin/env python3
"""gold_ws.py OUT N: on top of loop_ws.py's workspace (e2e/stock_dev_loop): N golden tests test/g/g_NNN_test.dart, each pumps
`LabCard(index: NNN)` (packages/counter_lib: text, an icon, colours) and compares it with test/g/goldens/g_NNN.png; each prints
`rdf-phase g_NNN pump=<us> golden=<us> pump2=<us>` (first pumpWidget, matchesGoldenFile, a second pumpWidget of another card). Targets g_NNN, `pubspec` set (the
project's fonts, as `flutter test` bundles them), tag `golden`, test_suite //:goldens. `LAB_PER_TEST = False` in
BUILD.bazel: the macro's default data (every file under test/); True: `test_data = False` and only the test's own golden."""
import sys
out, n = sys.argv[1], int(sys.argv[2])
def edit(path, f):
    p = f"{out}/{path}"; s = open(p).read(); t = f(s); assert t != s, path; open(p, "w").write(t)

open(f"{out}/packages/counter_lib/lib/lab_card.dart", "w").write("""import 'package:flutter/material.dart';

/// Not drawn: a label for assistive technology, so an edit here recompiles every golden test without changing a pixel.
const String labCardVersion = 'v0';

/// What the golden tests draw: one card per index.
class LabCard extends StatelessWidget {
  const LabCard({super.key, required this.index});

  final int index;

  @override
  Widget build(BuildContext context) {
    final Color colour = Color(0xFF000000 | ((index * 2654435761) & 0xFFFFFF));
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Center(
          child: RepaintBoundary(
            key: const ValueKey<String>('lab-card'),
            child: Semantics(
              label: 'lab card $labCardVersion',
              child: Container(
                width: 320,
                height: 200,
                color: colour,
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text('golden $index', style: const TextStyle(fontSize: 24, color: Colors.white)),
                    Row(children: <Widget>[
                      const Icon(Icons.star, color: Colors.amber),
                      const Icon(Icons.favorite, color: Colors.red),
                      Text(' x${index * 7}', style: const TextStyle(color: Colors.white)),
                    ]),
                    const Spacer(),
                    LinearProgressIndicator(value: (index % 10) / 10),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
""")
import os
os.makedirs(f"{out}/test/g/goldens", exist_ok=True)
for i in range(n):
    open(f"{out}/test/g/g_{i:03d}_test.dart", "w").write(f"""import 'package:counter_lib/lab_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {{
  testWidgets('golden {i:03d}', (WidgetTester tester) async {{
    final Stopwatch pump = Stopwatch()..start();
    await tester.pumpWidget(const LabCard(index: {i}));
    pump.stop();
    final Stopwatch golden = Stopwatch()..start();
    await expectLater(find.byKey(const ValueKey<String>('lab-card')), matchesGoldenFile('goldens/g_{i:03d}.png'));
    golden.stop();
    final Stopwatch pump2 = Stopwatch()..start();
    await tester.pumpWidget(const LabCard(index: {i + 1000}));
    pump2.stop();
    // ignore: avoid_print
    print('rdf-phase g_{i:03d} pump=${{pump.elapsedMicroseconds}} golden=${{golden.elapsedMicroseconds}} pump2=${{pump2.elapsedMicroseconds}}');
  }});
}}
""")

# The project's test config, plus a lab switch: LAB_LOCAL_CMP=1 swaps whatever comparator the harness installed for a plain
# LocalFileComparator rooted at the same directory (flutter test's own), to time matchesGoldenFile with each.
open(f"{out}/test/flutter_test_config.dart", "w").write("""import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'config_marker.dart';

/// Wraps every test under `test/`, as `flutter test` wraps them.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  configuredBy = 'test/flutter_test_config.dart';
  final GoldenFileComparator c = goldenFileComparator;
  if (Platform.environment['LAB_LOCAL_CMP'] == '1' && c is LocalFileComparator) {
    goldenFileComparator = LocalFileComparator(c.basedir.resolve('lab_test.dart'));
  }
  await testMain();
}
""")
def build(s):
    s = s.replace('load("@rules_flutter//flutter:defs.bzl", "flutter_application", "flutter_test")',
                  'load("@rules_flutter//flutter:defs.bzl", "flutter_application", "flutter_test", "flutter_test_assets")', 1)
    return s + f'''
LAB_PER_TEST = False

# True: the tests take no pubspec and run on one shared tree of the project (--@rules_flutter//flutter:test_assets=//:gold_assets).
LAB_SHARED = False

flutter_test_assets(
    name = "gold_assets",
    pub_packages = "@deps//packages",
    pubspec = "pubspec.yaml",
    pubspec_srcs = glob(["assets/**", "fonts/**", "shaders/**"]),
    deps = [
        "//packages/counter_lib",
        "@deps//:flutter",
        "@deps//:flutter_test",
    ],
)

GOLDEN_TESTS = {[f"g_{i:03d}" for i in range(n)]!r}

[flutter_test(
    name = t,
    package_name = "counter",
    size = "small",
    srcs = TEST_CONFIG,
    main = "test/g/%s_test.dart" % t,
    pubspec = None if LAB_SHARED else "pubspec.yaml",
    pubspec_srcs = [] if LAB_SHARED else glob(["assets/**", "fonts/**", "shaders/**"]),
    tags = ["golden"],
    target_compatible_with = ["@platforms//os:linux"],
    deps = [
        "//packages/counter_lib",
        "@deps//:flutter",
        "@deps//:flutter_test",
    ],
    test_data = not LAB_PER_TEST,
    data = ["test/g/goldens/%s.png" % t] if LAB_PER_TEST else [],
) for t in GOLDEN_TESTS]

test_suite(
    name = "goldens",
    tags = ["golden"],
)
'''
edit("BUILD.bazel", build)
compile(open(f"{out}/BUILD.bazel").read(), "BUILD.bazel", "exec")
