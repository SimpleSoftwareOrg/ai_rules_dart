"""`flutter_test(track_widget_creation)` takes a plain bool only (#1309)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:defs.bzl", "flutter_test", "flutter_test_group")
load("//flutter/private:flutter_kernel_module.bzl", "FlutterKernelModuleInfo")
load("//flutter/private:flutter_test.bzl", "track_widget_creation_problem")

visibility(["//flutter/tests/..."])

def _plain_values_impl(ctx):
    """Unset, True and False are what the initializer reads."""
    env = unittest.begin(ctx)
    for value in [None, True, False]:
        asserts.equals(env, None, track_widget_creation_problem(value), "value %r" % value)
    return unittest.end(env)

def _select_impl(ctx):
    """A select() fails, even one whose every branch is True, instead of building a test tracked only in part."""
    env = unittest.begin(ctx)
    for value in [
        select({"//conditions:default": True}),
        select({"@platforms//os:linux": True, "//conditions:default": False}),
    ]:
        problem = track_widget_creation_problem(value)
        asserts.true(env, problem != None, "a select() must be refused")
        asserts.true(env, "not a select" in (problem or ""), "the error names the select(): %r" % problem)
    return unittest.end(env)

_plain_values_test = unittest.make(_plain_values_impl)
_select_test = unittest.make(_select_impl)

_EdgesInfo = provider(
    doc = "How many modules the aspects of each dependency edge of a test compile.",
    fields = ["modules"],
)

def _edges_impl(_target, ctx):
    return [_EdgesInfo(modules = {
        edge: len([d for d in getattr(ctx.rule.attr, edge) if FlutterKernelModuleInfo in d])
        for edge in ["deps", "module_deps", "untracked_module_deps"]
    })]

_edges_aspect = aspect(implementation = _edges_impl)

def _one_edge_impl(ctx):
    """One edge of a test compiles modules; two would analyse every module of the closure twice."""
    env = analysistest.begin(ctx)
    modules = analysistest.target_under_test(env)[_EdgesInfo].modules
    asserts.equals(env, [ctx.attr.edge], [edge for edge, count in modules.items() if count], "the edges that compile modules")
    return analysistest.end(env)

_one_edge_test = analysistest.make(
    _one_edge_impl,
    attrs = {"edge": attr.string(mandatory = True)},
    extra_target_under_test_aspects = [_edges_aspect],
)

def _named_modules(action, content):
    """The outlines a module compile reads by the lines of its closure file, as the module compiler resolves them."""
    argv = action.argv
    roots = [argv[i + 1].split("/") for i, a in enumerate(argv) if a == "--closure-root"]
    lines = content[argv[argv.index("--closure-file") + 1]].split("\n")
    named = []
    for i, option in enumerate(lines):
        if option != "--input-kmod":
            continue
        name = lines[i + 1]
        if name.startswith("="):
            st, kind, rel = name[1:].split("|")
            found = [r for r in roots if r[2] == kind and "".join(r[1].partition("-ST-")[1:]) == st]
            name = "/".join(found[0] + [rel]) if found else "no --closure-root for " + name
        named.append(name)
    return named

def _group_reads_inputs_impl(ctx):
    """Every module a group's compiles name is one of their inputs, also where two output folders differ in the mode only."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    content = {f.path: a.content for a in actions if a.content != None for f in a.outputs.to_list()}
    compiles = [a for a in actions if a.mnemonic.startswith("DartKernel") and "--closure-file" in a.argv]
    asserts.true(env, len(compiles) > 1, "the entry and the members compile")
    for action in compiles:
        inputs = {f.path: None for f in action.inputs.to_list()}
        named = _named_modules(action, content)
        asserts.true(env, len(named) > 0, "%s names no module" % action.outputs.to_list()[0].path)
        asserts.equals(env, [], [n for n in named if n not in inputs], "%s names what is no input" % action.outputs.to_list()[0].path)
    return analysistest.end(env)

_group_plain_test = analysistest.make(_group_reads_inputs_impl)
_group_dbg_test = analysistest.make(_group_reads_inputs_impl, config_settings = {"//command_line_option:compilation_mode": "dbg"})
_group_opt_test = analysistest.make(_group_reads_inputs_impl, config_settings = {"//command_line_option:compilation_mode": "opt"})

def track_widget_creation_test_suite(name):
    """The tests of `flutter_test(track_widget_creation)`.

    Args:
      name: Name of the test suite.
    """
    unittest.suite(name + "_values", _plain_values_test, _select_test)
    tests = [":" + name + "_values"]
    main_file = name + "_main.dart"
    native.genrule(
        name = name + "_main_gen",
        outs = [main_file],
        cmd = "echo 'void main() {}' > $@",
    )
    for tracked, edge in [(True, "module_deps"), (False, "untracked_module_deps")]:
        subject = "%s_%s_subject" % (name, edge)
        flutter_test(
            name = subject,
            main = main_file,
            package_name = "track_widget_creation_subject",
            tags = ["manual", "no-dart-analyze", "no-dart-format"],
            track_widget_creation = tracked,
            deps = [
                "//flutter/tests/modular_api_sdk_fixture:fake_flutter_test_sdk",
                "//flutter/tests/shared_test_part_fixture/small63",
            ],
        )
        _one_edge_test(
            name = "%s_%s" % (name, edge),
            edge = edge,
            target_under_test = ":" + subject,
        )
        tests.append(":%s_%s" % (name, edge))
    flutter_test(
        name = name + "_member",
        main = name + "_member.dart",
        package_name = "track_widget_creation_subject",
        tags = ["manual", "no-dart-analyze", "no-dart-format"],
        track_widget_creation = True,
        deps = [
            "//flutter/tests/modular_api_sdk_fixture:fake_flutter_test_sdk",
            "//flutter/tests/shared_test_part_fixture/small63",
        ],
    )
    native.genrule(
        name = name + "_member_gen",
        outs = [name + "_member.dart"],
        cmd = "echo 'void main() {}' > $@",
    )
    flutter_test_group(
        name = name + "_group",
        tags = ["manual"],
        tests = [
            ":" + name + "_module_deps_subject",
            ":" + name + "_member",
        ],
    )
    for mode, test in [("plain", _group_plain_test), ("dbg", _group_dbg_test), ("opt", _group_opt_test)]:
        test(
            name = "%s_group_%s" % (name, mode),
            target_compatible_with = select({
                "@platforms//os:windows": ["@platforms//:incompatible"],
                "//conditions:default": [],
            }),
            target_under_test = ":" + name + "_group",
        )
        tests.append(":%s_group_%s" % (name, mode))
    native.test_suite(name = name, tests = tests)
