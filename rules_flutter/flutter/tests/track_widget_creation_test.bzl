"""`flutter_test(track_widget_creation)` takes a plain bool only (#1309)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:defs.bzl", "flutter_test")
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
    native.test_suite(name = name, tests = tests)
