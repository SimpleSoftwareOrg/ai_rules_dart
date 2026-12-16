"""Analysis and unit tests for per-project `flutter_test` asset sharing and `test_assets`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:defs.bzl", "flutter_test", "flutter_test_assets")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:flutter_test_assets.bzl", "TEST_ASSETS_TARGET", "project_test_assets")

visibility(["//flutter/tests/..."])

_PACKAGE = "inputs_fixture"
_MAIN = "lib/language_version_main.dart"
_DEPS = ["//flutter/tests/flutter_test_analyze_fixture/fake_test_api"]
_FLAG = str(Label("//flutter:test_assets"))
_CUSTOM_IN_TESTS = str(Label("//flutter/tests:_sharing_custom_assets"))
_OTHER_IN_TESTS = str(Label("//flutter/tests:_sharing_other_assets"))
_FIXTURE_PKG = "//flutter/tests/test_assets_sharing_fixture:"

def _bundles(env):
    return [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterAssets"]

def _kernel_compiles(env):
    return [a for a in analysistest.target_actions(env) if a.mnemonic == "DartKernel"]

def _tree_basenames(env):
    return [f.basename for f in analysistest.target_under_test(env)[OutputGroupInfo].test_assets.to_list()]

def _uses_shared_tree_test_impl(ctx):
    """A test sharing a `flutter_test_assets` tree registers no `FlutterAssets` action."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, [], _bundles(env))
    asserts.equals(env, [ctx.attr.expected_tree], _tree_basenames(env))
    tree = target[OutputGroupInfo].test_assets.to_list()[0]
    asserts.true(env, target[RunEnvironmentInfo].environment["FLUTTER_TEST_ASSETS"].endswith("/" + tree.basename))
    asserts.true(env, tree in target[DefaultInfo].default_runfiles.files.to_list())
    if ctx.attr.expected_main:
        kernels = _kernel_compiles(env)
        asserts.true(env, len(kernels) >= 1)
        if kernels:
            inputs = [f.basename for f in kernels[0].inputs.to_list()]
            asserts.true(env, ctx.attr.expected_main in inputs, "expected %s in %s" % (ctx.attr.expected_main, inputs))
    return analysistest.end(env)

_uses_shared_tree_test = analysistest.make(
    _uses_shared_tree_test_impl,
    attrs = {
        "expected_tree": attr.string(mandatory = True),
        "expected_main": attr.string(),
    },
)

_explicit_beats_flag_test = analysistest.make(
    _uses_shared_tree_test_impl,
    attrs = {
        "expected_tree": attr.string(mandatory = True),
        "expected_main": attr.string(),
    },
    config_settings = {_FLAG: _OTHER_IN_TESTS},
)

def _own_bundle_test_impl(ctx):
    """A test keeping its own bundle registers one `FlutterAssets` action with its tree."""
    env = analysistest.begin(ctx)
    bundles = _bundles(env)
    asserts.equals(env, 1, len(bundles))
    asserts.equals(env, [ctx.attr.expected_tree], _tree_basenames(env))
    if bundles and ctx.attr.required_input:
        inputs = [f.basename for f in bundles[0].inputs.to_list()]
        asserts.true(
            env,
            ctx.attr.required_input in inputs,
            "expected %s in FlutterAssets inputs %s" % (ctx.attr.required_input, inputs),
        )
    return analysistest.end(env)

_own_bundle_test = analysistest.make(
    _own_bundle_test_impl,
    attrs = {
        "expected_tree": attr.string(mandatory = True),
        "required_input": attr.string(),
    },
)

_false_beats_flag_test = analysistest.make(
    _own_bundle_test_impl,
    attrs = {
        "expected_tree": attr.string(mandatory = True),
        "required_input": attr.string(),
    },
    config_settings = {_FLAG: _CUSTOM_IN_TESTS},
)

def _macro_select_and_outside_project_test_impl(ctx):
    """Reports any macro-phase `project_test_assets` check failures."""
    env = unittest.begin(ctx)
    asserts.equals(env, [], ctx.attr.problems)
    return unittest.end(env)

_macro_select_and_outside_project_test = unittest.make(
    _macro_select_and_outside_project_test_impl,
    attrs = {"problems": attr.string_list()},
)

def _collect_macro_unit_problems():
    problems = []
    fake_projects = {
        native.package_name(): struct(name = "pkg", language_version = "3.12", license = "LICENSE"),
    }
    hub_pkgs = Label("//flutter/tests:_sharing_custom_assets")

    # `test_assets = False` maps to `no_test_assets` even outside PROJECTS.
    kwargs = {"test_assets": False, "main": _MAIN}
    project_test_assets("t", kwargs, {}, hub_packages = hub_pkgs)
    expected_false = {"main": _MAIN, "test_assets": Label("//flutter/private:no_test_assets")}
    if kwargs != expected_false:
        problems.append("outside PROJECTS test_assets=False: got %r, want %r" % (kwargs, expected_false))

    # `select()` on pubspec, pubspec_srcs, asset_transformers, build_name, build_number, or pub_packages skips sharing.
    for attr_name, val in [
        ("pubspec", select({"//conditions:default": "pubspec.yaml"})),
        ("pubspec_srcs", select({"//conditions:default": ["a.txt"]})),
        ("asset_transformers", select({"//conditions:default": {}})),
        ("build_name", select({"//conditions:default": "1.0"})),
        ("build_number", select({"//conditions:default": "1"})),
        ("pub_packages", select({"//conditions:default": str(hub_pkgs)})),
    ]:
        kwargs = {
            "pubspec": "pubspec.yaml",
            "pub_packages": hub_pkgs,
        }
        kwargs[attr_name] = val
        project_test_assets("t", kwargs, fake_projects, hub_packages = hub_pkgs)
        if "test_assets" in kwargs:
            problems.append("select() on %s must skip sharing" % attr_name)
    return problems

def test_assets_sharing_test_suite(name):
    """Instantiates rule-level and fixture-backed tests for per-project `test_assets` sharing.

    Args:
        name: The test suite name.
    """
    flutter_test_assets(
        name = "_sharing_custom_assets",
        pubspec = "test_assets_fixture/pubspec.yaml",
        pubspec_srcs = ["test_assets_fixture/asset.txt"],
        tags = ["manual"],
        testonly = True,
    )
    flutter_test_assets(
        name = "_sharing_other_assets",
        tags = ["manual"],
        testonly = True,
    )

    flutter_test(
        name = "_rule_explicit_with_pubspec",
        main = _MAIN,
        package_name = _PACKAGE,
        pubspec = "test_assets_fixture/pubspec.yaml",
        pubspec_srcs = ["test_assets_fixture/asset.txt"],
        tags = ["manual"],
        test_assets = ":_sharing_custom_assets",
        deps = _DEPS,
    )
    flutter_test(
        name = "_rule_explicit_over_flag",
        main = _MAIN,
        package_name = _PACKAGE,
        tags = ["manual"],
        test_assets = ":_sharing_custom_assets",
        deps = _DEPS,
    )
    flutter_test(
        name = "_rule_false_over_flag",
        main = _MAIN,
        package_name = _PACKAGE,
        tags = ["manual"],
        test_assets = False,
        deps = _DEPS,
    )
    flutter_test(
        name = "_rule_native_assets_keeps_own",
        main = _MAIN,
        package_name = _PACKAGE,
        tags = ["manual"],
        test_assets = ":_sharing_custom_assets",
        deps = _DEPS + ["//flutter/tests/dart_asset_fixture:asset_fixture"],
    )

    tests = []

    for suffix, rule, kwargs in [
        ("rule_explicit_with_pubspec", _uses_shared_tree_test, {"target_under_test": ":_rule_explicit_with_pubspec", "expected_tree": "_sharing_custom_assets_flutter_assets"}),
        ("rule_explicit_over_flag", _explicit_beats_flag_test, {"target_under_test": ":_rule_explicit_over_flag", "expected_tree": "_sharing_custom_assets_flutter_assets"}),
        ("rule_false_over_flag", _false_beats_flag_test, {"target_under_test": ":_rule_false_over_flag", "expected_tree": "_rule_false_over_flag_flutter_assets"}),
        ("rule_native_assets_keeps_own", _own_bundle_test, {"target_under_test": ":_rule_native_assets_keeps_own", "expected_tree": "_rule_native_assets_keeps_own_flutter_assets"}),
        ("fixture_shared_first", _uses_shared_tree_test, {"target_under_test": _FIXTURE_PKG + "shared_first", "expected_tree": TEST_ASSETS_TARGET + "_flutter_assets", "expected_main": "a_test.dart"}),
        ("fixture_shared_second", _uses_shared_tree_test, {"target_under_test": _FIXTURE_PKG + "shared_second", "expected_tree": TEST_ASSETS_TARGET + "_flutter_assets", "expected_main": "b_test.dart"}),
        ("fixture_explicit_override", _uses_shared_tree_test, {"target_under_test": _FIXTURE_PKG + "explicit_override", "expected_tree": "_explicit_assets_flutter_assets"}),
        ("fixture_opt_out_false", _own_bundle_test, {"target_under_test": _FIXTURE_PKG + "opt_out_false", "expected_tree": "opt_out_false_flutter_assets"}),
        ("fixture_extra_pubspec_srcs", _own_bundle_test, {"target_under_test": _FIXTURE_PKG + "extra_pubspec_srcs", "expected_tree": "extra_pubspec_srcs_flutter_assets", "required_input": "extra.txt"}),
        ("fixture_empty_pubspec_srcs", _own_bundle_test, {"target_under_test": _FIXTURE_PKG + "empty_pubspec_srcs", "expected_tree": "empty_pubspec_srcs_flutter_assets"}),
        ("fixture_asset_transformers", _own_bundle_test, {"target_under_test": _FIXTURE_PKG + "with_asset_transformers", "expected_tree": "with_asset_transformers_flutter_assets"}),
        ("fixture_build_name", _own_bundle_test, {"target_under_test": _FIXTURE_PKG + "with_build_name", "expected_tree": "with_build_name_flutter_assets"}),
        ("fixture_build_number", _own_bundle_test, {"target_under_test": _FIXTURE_PKG + "with_build_number", "expected_tree": "with_build_number_flutter_assets"}),
        ("fixture_different_pubspec", _own_bundle_test, {"target_under_test": _FIXTURE_PKG + "different_pubspec", "expected_tree": "different_pubspec_flutter_assets"}),
        ("fixture_different_pub_packages", _own_bundle_test, {"target_under_test": _FIXTURE_PKG + "different_pub_packages", "expected_tree": "different_pub_packages_flutter_assets"}),
        ("fixture_with_native_assets", _own_bundle_test, {"target_under_test": _FIXTURE_PKG + "with_native_assets", "expected_tree": "with_native_assets_flutter_assets"}),
        ("fixture_select_pubspec_srcs", _own_bundle_test, {"target_under_test": _FIXTURE_PKG + "select_pubspec_srcs", "expected_tree": "select_pubspec_srcs_flutter_assets"}),
        ("fixture_select_test_assets", _uses_shared_tree_test, {"target_under_test": _FIXTURE_PKG + "select_test_assets", "expected_tree": "_explicit_assets_flutter_assets"}),
    ]:
        t = name + "_" + suffix
        rule(name = t, target_compatible_with = HOST_COMPATIBLE, **kwargs)
        tests.append(":" + t)

    unit_test = name + "_unit"
    _macro_select_and_outside_project_test(
        name = unit_test,
        problems = _collect_macro_unit_problems(),
        size = "small",
    )
    tests.append(":" + unit_test)
    tests.append(_FIXTURE_PKG + "shared_target_test")

    native.test_suite(name = name, tests = tests)
