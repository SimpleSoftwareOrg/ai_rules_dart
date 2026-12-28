"""Test groups for every place that can create a widget binding, with generated files."""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_flutter//flutter:defs.bzl", "flutter_test", "flutter_test_group")

_BINDINGS = {
    "custom": "CustomBinding.ensureInitialized()",
    "test": "TestWidgetsFlutterBinding.ensureInitialized()",
    "widgets": "WidgetsFlutterBinding.ensureInitialized()",
}

_IMPORTS = [
    "// ignore_for_file: unused_import",
    "import 'dart:async';",
    "import 'package:flutter/widgets.dart';",
    "import 'package:flutter_test/flutter_test.dart';",
    "import '../look.dart';",
]

# `p` files have plain tests only, `w` files a widget test too.
_FILES = [kind + number for kind in "pw".elems() for number in "123".elems()]

# The files of a group, the one that creates the binding first: its kind, then the others.
_SHAPES = {
    "mixed_p": ("p", ["w1", "p1"]),
    "mixed_w": ("w", ["p1", "p2"]),
    "plain": ("p", ["p1", "p2"]),
    "widget": ("w", ["w1", "w2"]),
}

def _config(folder, place, make):
    write_file(
        name = folder + "_config",
        out = folder + "/flutter_test_config.dart",
        content = _IMPORTS + [
            "Future<void> testExecutable(FutureOr<void> Function() testMain) async {",
            {
                "setup": "  setUp(() => %s);",
                "setupall": "  setUpAll(() => %s);",
                "top": "  %s;",
            }[place] % make,
            "  await testMain();",
            "}",
            "",
        ],
    )

def _file(folder, name, kind, has_config, place = None, make = None):
    body = ["  lookInMain();"]
    if place == "main":
        body.append("  %s;" % make)
    if kind == "w":
        body.append("  testWidgets('pumps', (tester) => tester.pumpWidget(const SizedBox()));")
    if place == "setupall":
        body.append("  setUpAll(() => %s);" % make)
    if place == "setup":
        body.append("  setUp(() => %s);" % make)
    body.append("  lookInTests('test');")
    if place == "test":
        body.append("  test('creates the binding', () => %s);" % make)
        body.append("  lookInTests('later test');")
    body.append("  makeDirty();")
    return _target(folder, name, body, has_config)

def _target(folder, name, body, has_config):
    target = "%s_%s" % (folder, name)
    main = "%s/%s_test.dart" % (folder, name)
    write_file(
        name = target + "_main",
        out = main,
        content = _IMPORTS + ["void main() {"] + body + ["}", ""],
    )
    flutter_test(
        name = target,
        package_name = "binding_table",
        size = "small",
        srcs = ["look.dart"] + ([folder + "/flutter_test_config.dart"] if has_config else []),
        data = ["pubspec.yaml"],
        main = main,
        tags = ["manual"],
        deps = [
            "@deps//:flutter",
            "@deps//:flutter_test",
        ],
    )
    return ":" + target

def _remedy(folder, place, make, has_config):
    """Two clean files that both create the binding, refused, and with the line that the refusal asks for.

    Args:
      folder: Folder of the files.
      place: Where the files create it: `main` or `setupall`.
      make: The call that creates it.
      has_config: Whether the folder has a flutter_test_config.dart.

    Returns:
      The labels: the refused group, the group whose first file has the line, the one whose files
      both have it, and the files alone.
    """
    prefix = "remedy_%s_%s" % (folder, place)
    files = {}
    for number in ["1", "2"]:
        for suffix, first_line in {
            "": [],
            "_with": ["  TestWidgetsFlutterBinding.ensureInitialized();"],
        }.items():
            body = first_line + ["  %s;" % make if place == "main" else "  setUpAll(() => %s);" % make]
            files[number + suffix] = _target(folder, "%s_%s" % (place, number + suffix), body + [
                "  lookInTests('test');",
                "  makeDirty();",
            ], has_config)
    groups = {
        "refused": ["1", "2"],
        "with_first": ["1_with", "2"],
        "with_all": ["1_with", "2_with"],
    }
    for group, members in groups.items():
        flutter_test_group(
            name = "%s_%s" % (prefix, group),
            size = "small",
            tags = ["manual"],
            tests = [files[member] for member in members],
        )
    return struct(
        refused = ":%s_refused" % prefix,
        with_first = ":%s_with_first" % prefix,
        with_all = ":%s_with_all" % prefix,
        files = files,
    )

def _groups(name, folder, shapes, maker):
    groups = []
    for shape in shapes:
        kind, others = _SHAPES[shape]
        first, second = ["%s_%s" % (folder, other) for other in others]
        made = maker % kind
        for order, tests in {
            "first": [made, first, second],
            "later": [first, made, second],
        }.items():
            group = "%s_%s_%s" % (name, shape, order)
            flutter_test_group(
                name = group,
                size = "small",
                tags = ["manual"],
                tests = [":" + test for test in tests],
            )
            groups.append(":" + group)
    return groups

def binding_table(name):
    """Declares the table: who creates the binding, of which class, in which group, first or later.

    Args:
      name: Prefix of three test_suites. `<name>_all` has every group and every file alone,
        `<name>_same` the groups whose files must do the same as alone, with those files, and
        `<name>_refused` a group for every way in which a file is refused.
    """
    refused = []
    tests = [_file("none", file, file[0], False) for file in _FILES]
    same = [test for test in tests if test.startswith(":none_p")]
    tests += _groups("never", "none", ["plain", "mixed_p"], "none_%s3")
    same += [":never_plain_first", ":never_plain_later"]
    tests += _groups("by_test_widgets", "none", ["widget", "mixed_w"], "none_%s3")
    for binding, make in _BINDINGS.items():
        for place in ["top", "setupall", "setup"]:
            folder = "config_%s_%s" % (place, binding)
            _config(folder, place, make)
            tests += [_file(folder, file, file[0], True) for file in _FILES]
            tests += _groups(folder, folder, _SHAPES, folder + "_%s3")
            same += [":%s_p%s" % (folder, number) for number in "123".elems()]
            same += [":%s_plain_%s" % (folder, order) for order in ["first", "later"]]
        for place in ["main", "setupall", "setup", "test"]:
            maker = "%s_%s" % (place, binding)
            tests += [_file("none", "%s_%s" % (maker, kind), kind, False, place, make) for kind in "pw".elems()]
            tests += _groups("file_" + maker, "none", _SHAPES, "none_" + maker + "_%s")

            # A `main()` may create the binding that a widget test would.
            if maker != "main_test":
                refused.append(":file_%s_plain_first" % maker)
    refused.append(":file_main_custom_widget_first")
    by_setupall = _remedy("clean", "setupall", _BINDINGS["test"], False)
    refused.append(by_setupall.refused)
    same += [by_setupall.with_first, by_setupall.files["1_with"], by_setupall.files["2"]]
    others = [
        _remedy("clean", "main", _BINDINGS["widgets"], False),
        _remedy("config_setup_test", "setupall", _BINDINGS["test"], True),
    ]
    for remedy in [by_setupall] + others:
        tests += [remedy.refused, remedy.with_first, remedy.with_all] + remedy.files.values()
    for suite, members in {
        "all": tests,
        "refused": refused,
        "same": same,
    }.items():
        native.test_suite(
            name = "%s_%s" % (name, suite),
            tags = ["manual"],
            tests = members,
        )
