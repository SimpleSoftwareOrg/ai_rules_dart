"""Unit tests for the library scope a `flutter_test` coverage run is limited to.

The VM is asked only for these URI prefixes, so the list must name the test's
own code exactly as the compile path does, and nothing generated.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:utils.bzl", "CoverageOriginInfo")
load("//flutter/private:flutter_test.bzl", "test_coverage_libraries")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _file(short_path):
    return struct(path = short_path, short_path = short_path, owner = None)

def _scope_with_package_test_impl(ctx):
    """Package prefix, then main, then srcs; no duplicate, nothing generated."""
    env = unittest.begin(ctx)
    main = _file("pkg/test/a_test.dart")
    lib_src = _file("pkg/lib/src/b.dart")
    asserts.equals(
        env,
        [
            "package:hello_world/",
            "org-dartlang-app:///pkg/test/a_test.dart",
            "package:hello_world/src/b.dart",
        ],
        test_coverage_libraries("hello_world", "pkg", main, [main, lib_src]),
    )
    return unittest.end(env)

def _scope_without_package_test_impl(ctx):
    """With no `package_name` only the sources' URIs, never `package:/`."""
    env = unittest.begin(ctx)
    main = _file("pkg/test/a_test.dart")
    other = _file("pkg/test/b.dart")
    result = test_coverage_libraries("", "pkg", main, [other])
    asserts.equals(
        env,
        [
            "org-dartlang-app:///pkg/test/a_test.dart",
            "org-dartlang-app:///pkg/test/b.dart",
        ],
        result,
    )
    asserts.false(env, "package:/" in result)
    return unittest.end(env)

_scope_with_package_test = unittest.make(_scope_with_package_test_impl)
_scope_without_package_test = unittest.make(_scope_without_package_test_impl)

_FILTER_LOCAL_PKGS = "^//flutter/tests/coverage_fixture[/:]"

def _origin_and_instrumented_test_impl(ctx):
    """Checks InstrumentedFilesInfo and CoverageOriginInfo on libraries/plugins/tests."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(env, InstrumentedFilesInfo in target, "%s missing InstrumentedFilesInfo" % target.label)
    if InstrumentedFilesInfo in target:
        files = target[InstrumentedFilesInfo].instrumented_files.to_list()
        basenames = [f.basename for f in files]
        for want in ctx.attr.expected_instrumented:
            asserts.true(env, want in basenames, "%s missing from instrumented_files: %s" % (want, basenames))
        for no in ctx.attr.absent_instrumented:
            asserts.false(env, no in basenames, "%s must not be in instrumented_files: %s" % (no, basenames))
        for f in files:
            asserts.equals(env, "dart", f.extension, "%s is non-Dart in instrumented_files" % f.short_path)
    if ctx.attr.check_origins:
        asserts.true(env, CoverageOriginInfo in target, "%s missing CoverageOriginInfo" % target.label)
        if CoverageOriginInfo in target:
            origins = [f.basename for f in target[CoverageOriginInfo].sources.to_list()]
            for want in ctx.attr.expected_instrumented:
                asserts.true(env, want in origins, "%s missing from CoverageOriginInfo.sources: %s" % (want, origins))
            for no in ctx.attr.absent_instrumented:
                asserts.false(env, no in origins, "%s must not be in CoverageOriginInfo.sources: %s" % (no, origins))
    return analysistest.end(env)

_instrumented_in_scope_test = analysistest.make(
    _origin_and_instrumented_test_impl,
    config_settings = {
        "//command_line_option:collect_code_coverage": True,
        "//command_line_option:instrumentation_filter": _FILTER_LOCAL_PKGS,
        "//command_line_option:instrument_test_targets": False,
    },
    attrs = {
        "absent_instrumented": attr.string_list(),
        "check_origins": attr.bool(default = True),
        "expected_instrumented": attr.string_list(),
    },
)

_instrumented_with_test_targets_test = analysistest.make(
    _origin_and_instrumented_test_impl,
    config_settings = {
        "//command_line_option:collect_code_coverage": True,
        "//command_line_option:instrumentation_filter": _FILTER_LOCAL_PKGS,
        "//command_line_option:instrument_test_targets": True,
    },
    attrs = {
        "absent_instrumented": attr.string_list(),
        "check_origins": attr.bool(default = False),
        "expected_instrumented": attr.string_list(),
    },
)

_instrumented_filtered_out_test = analysistest.make(
    _origin_and_instrumented_test_impl,
    config_settings = {
        "//command_line_option:collect_code_coverage": True,
        "//command_line_option:instrumentation_filter": "^//nonexistent_pkg_for_test/",
        "//command_line_option:instrument_test_targets": True,
    },
    attrs = {
        "absent_instrumented": attr.string_list(),
        "check_origins": attr.bool(default = True),
        "expected_instrumented": attr.string_list(),
    },
)

_COVERAGE_SUFFIXES = (
    ".coverage_map.json",
    ".coverage_map.unused_inputs",
    ".coverage_ignores.json",
    ".coverage_generated",
    ".coverage_roots.json",
)

def _flutter_test_coverage_off_impl(ctx):
    """When coverage_enabled = False, flutter_test registers zero coverage actions or env vars."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = analysistest.target_actions(env)
    asserts.false(
        env,
        "DartCoverageMap" in [a.mnemonic for a in actions],
        "DartCoverageMap action must not exist when coverage is disabled",
    )
    cov_outputs = [
        f.basename
        for a in actions
        for f in a.outputs.to_list()
        if f.basename.endswith(_COVERAGE_SUFFIXES)
    ]
    asserts.equals(env, [], cov_outputs)
    cov_runfiles = [
        f.basename
        for f in target[DefaultInfo].default_runfiles.files.to_list()
        if f.basename.endswith(_COVERAGE_SUFFIXES)
    ]
    asserts.equals(env, [], cov_runfiles)
    run_env = target[RunEnvironmentInfo].environment
    asserts.false(env, "RULES_DART_COVERAGE_MAP" in run_env)
    asserts.false(env, "RULES_DART_COVERAGE_IGNORES" in run_env)
    asserts.false(env, "RULES_DART_COVERAGE_GENERATED" in run_env)
    asserts.false(env, "FLUTTER_TEST_COVERAGE_ROOTS" in run_env)
    return analysistest.end(env)

_flutter_test_coverage_off_test = analysistest.make(_flutter_test_coverage_off_impl)

def _flutter_test_coverage_on_impl(ctx):
    """When coverage_enabled = True, flutter_test emits DartCoverageMap(--scheme org-dartlang-app) + env."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartCoverageMap"]
    asserts.equals(env, 1, len(actions))
    if len(actions) == 1:
        outputs = sorted([f.basename for f in actions[0].outputs.to_list()])
        asserts.equals(
            env,
            sorted([ctx.attr.expected_map, ctx.attr.expected_unused, ctx.attr.expected_ignores]),
            outputs,
        )
        args = actions[0].argv
        asserts.true(env, "--scheme" in args, "missing --scheme in DartCoverageMap argv: %s" % args)
        scheme_idx = args.index("--scheme")
        asserts.equals(env, "org-dartlang-app", args[scheme_idx + 1])

    runfiles = [f.basename for f in target[DefaultInfo].default_runfiles.files.to_list()]
    asserts.true(env, ctx.attr.expected_map in runfiles, "coverage map missing from runfiles")
    asserts.true(env, ctx.attr.expected_ignores in runfiles, "the ignored lines are missing from runfiles")
    asserts.true(env, ctx.attr.expected_generated in runfiles, "coverage_generated missing from runfiles")
    asserts.false(env, ctx.attr.expected_unused in runfiles, "unused_inputs must not ship in runfiles")

    # An edit of a library's source must not change the inputs of a test that does not reach it.
    asserts.equals(env, [], [f for f in ["a.dart", "p.dart"] if f in runfiles])

    run_env = target[RunEnvironmentInfo].environment
    asserts.true(env, run_env.get("RULES_DART_COVERAGE_MAP", "").endswith("/" + ctx.attr.expected_map))
    asserts.true(env, run_env.get("RULES_DART_COVERAGE_IGNORES", "").endswith("/" + ctx.attr.expected_ignores))
    asserts.true(env, run_env.get("RULES_DART_COVERAGE_GENERATED", "").endswith("/" + ctx.attr.expected_generated))
    asserts.false(env, "FLUTTER_TEST_COVERAGE_ROOTS" in run_env)
    return analysistest.end(env)

_flutter_test_coverage_on_test = analysistest.make(
    _flutter_test_coverage_on_impl,
    config_settings = {
        "//command_line_option:collect_code_coverage": True,
        "//command_line_option:instrumentation_filter": _FILTER_LOCAL_PKGS,
    },
    attrs = {
        "expected_generated": attr.string(mandatory = True),
        "expected_ignores": attr.string(mandatory = True),
        "expected_map": attr.string(mandatory = True),
        "expected_unused": attr.string(mandatory = True),
    },
)

def _flutter_test_branch_coverage_impl(ctx):
    """The branch_coverage flag reaches the runner as FLUTTER_TEST_BRANCH_COVERAGE."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    run_env = target[RunEnvironmentInfo].environment
    if ctx.attr.enabled:
        asserts.equals(env, "1", run_env.get("FLUTTER_TEST_BRANCH_COVERAGE"))
    else:
        asserts.false(env, "FLUTTER_TEST_BRANCH_COVERAGE" in run_env)
    return analysistest.end(env)

def _branch_coverage_test(enabled):
    return analysistest.make(
        _flutter_test_branch_coverage_impl,
        config_settings = {
            "//command_line_option:collect_code_coverage": True,
            "//command_line_option:instrumentation_filter": _FILTER_LOCAL_PKGS,
            str(Label("//flutter:branch_coverage")): enabled,
        },
        attrs = {"enabled": attr.bool(mandatory = True)},
    )

_flutter_test_branch_coverage_on_test = _branch_coverage_test(True)
_flutter_test_branch_coverage_off_test = _branch_coverage_test(False)

def flutter_test_coverage_test_suite(name):
    """Defines the coverage-scope unit and analysis tests.

    Args:
        name: The name of the `test_suite`.
    """
    unit_suite = name + "_unit"
    small_unittest_suite(
        unit_suite,
        _scope_with_package_test,
        _scope_without_package_test,
    )

    analysis_tests = [
        name + "_lib_instrumented",
        name + "_lib_filtered_out",
        name + "_plugin_instrumented",
        name + "_test_filter_no_test_targets",
        name + "_test_filter_with_test_targets",
        name + "_test_coverage_off",
        name + "_test_coverage_on",
        name + "_test_branch_coverage_on",
        name + "_test_branch_coverage_off",
    ]
    _instrumented_in_scope_test(
        name = name + "_lib_instrumented",
        target_under_test = "//flutter/tests/coverage_fixture:cov_lib",
        expected_instrumented = ["a.dart"],
        absent_instrumented = ["non_dart.txt"],
        size = "small",
    )
    _instrumented_filtered_out_test(
        name = name + "_lib_filtered_out",
        target_under_test = "//flutter/tests/coverage_fixture:cov_lib",
        expected_instrumented = [],
        absent_instrumented = ["a.dart"],
        size = "small",
    )
    _instrumented_in_scope_test(
        name = name + "_plugin_instrumented",
        target_under_test = "//flutter/tests/coverage_fixture/plugin:cov_plugin",
        expected_instrumented = ["p.dart", "a.dart"],
        size = "small",
    )
    _instrumented_in_scope_test(
        name = name + "_test_filter_no_test_targets",
        target_under_test = "//flutter/tests/coverage_fixture/test:cov_flutter_test",
        check_origins = False,
        expected_instrumented = ["a.dart", "p.dart"],
        absent_instrumented = ["main_test.dart", "test_api.dart"],
        size = "small",
    )
    _instrumented_with_test_targets_test(
        name = name + "_test_filter_with_test_targets",
        target_under_test = "//flutter/tests/coverage_fixture/test:cov_flutter_test",
        expected_instrumented = ["a.dart", "p.dart", "main_test.dart"],
        absent_instrumented = ["test_api.dart"],
        size = "small",
    )
    _flutter_test_coverage_off_test(
        name = name + "_test_coverage_off",
        target_under_test = "//flutter/tests/coverage_fixture/test:cov_flutter_test",
        size = "small",
    )
    _flutter_test_coverage_on_test(
        name = name + "_test_coverage_on",
        target_under_test = "//flutter/tests/coverage_fixture/test:cov_flutter_test",
        expected_map = "cov_flutter_test.coverage_map.json",
        expected_unused = "cov_flutter_test.coverage_map.unused_inputs",
        expected_generated = "cov_flutter_test.coverage_generated",
        expected_ignores = "cov_flutter_test.coverage_ignores.json",
        size = "small",
    )
    _flutter_test_branch_coverage_on_test(
        name = name + "_test_branch_coverage_on",
        target_under_test = "//flutter/tests/coverage_fixture/test:cov_flutter_test",
        enabled = True,
        size = "small",
    )
    _flutter_test_branch_coverage_off_test(
        name = name + "_test_branch_coverage_off",
        target_under_test = "//flutter/tests/coverage_fixture/test:cov_flutter_test",
        enabled = False,
        size = "small",
    )

    native.test_suite(
        name = name,
        tests = [":" + unit_suite] + [":" + t for t in analysis_tests],
    )
