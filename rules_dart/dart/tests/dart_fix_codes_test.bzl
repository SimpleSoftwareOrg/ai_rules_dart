"""Analysis tests for `//dart:fix_codes` reaching `DartFix` and not `DartAnalyze`."""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:util.bzl", "util")
load("//dart:defs.bzl", "dart_test")
load("//dart/private:dart_analyze_aspect.bzl", "dart_analyze")
load("//dart/private:dart_analyzer_summary.bzl", "dart_analyzer_summary")

visibility(["//dart/..."])

_FIX_CODES_FLAG = str(Label("//dart:fix_codes"))
_FIX_OUTPUTS_FLAG = str(Label("//dart:analyzer_fix_outputs"))
_TESTING_ASPECT = util.make_testing_aspect([dart_analyze, dart_analyzer_summary])
_TARGET = "//dart/tests/options_staging_fixture/pkg_a"

def _fix_codes_args_test_impl(env, target):
    """Asserts `DartFix` receives every selected code and `DartAnalyze` none."""
    fix = env.expect.that_target(target).action_named("DartFix")
    env.expect.that_collection(fix.actual.argv).contains_at_least([
        "--code=annotate_overrides",
        "--code=prefer_final_locals",
    ])
    analyze = env.expect.that_target(target).action_named("DartAnalyze")
    env.expect.that_collection([
        arg
        for arg in analyze.actual.argv
        if arg.startswith("--code")
    ]).has_size(0)

def dart_fix_codes_test_suite(name):
    """Declares tests for fix code selection on the `dart_analyze` aspect.

    Args:
      name: Name prefix of the generated test targets.
    """
    analysis_test(
        name = name + "_args_test",
        attr_values = {"size": "small"},
        config_settings = {
            _FIX_CODES_FLAG: [
                "annotate_overrides",
                "prefer_final_locals",
            ],
            _FIX_OUTPUTS_FLAG: True,
        },
        impl = _fix_codes_args_test_impl,
        target = _TARGET,
        testing_aspect = _TESTING_ASPECT,
    )
    dart_test(
        name = name + "_applier_cli_test",
        size = "small",
        args = ["$(rlocationpath //dart/private/tools:fix_applier)"],
        data = ["//dart/private/tools:fix_applier"],
        main = "dart_fix_codes_cli_test.dart",
        deps = [
            "//dart/runfiles",
            "@ext_pub_deps//:test",
        ],
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_applier_cli_test",
            ":" + name + "_args_test",
        ],
    )
