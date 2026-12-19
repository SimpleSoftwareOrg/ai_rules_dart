"""Bazel-level tests for `fatal_infos` and `fatal_warnings` on `dart_analysis_config`.

Covers all three analysis paths:
1. Summary mode (`//dart:analyzer_summaries=True`, `analyzer_summary`).
2. Full-source worker fallback (`//dart:analyzer_summaries=False`,
   `dart_analyze_summary_fallback.bzl`).
3. Stock SDK fallback (`analyze_runner` on SDKs < 3.13 / > 3.14 or closures
   with an unbacked `_embedder.yaml`).

For summary mode and fallback summary mode, `_analyzed_report_probe` transitions
`//dart:analysis_config` and `//dart:analyzer_summaries` and collects the real
`dart_analyze` output group file (`.analyzed`), which
`fatal_severity_report_test.dart` reads directly from runfiles.
"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:util.bzl", "util")
load("//dart:defs.bzl", "dart_test")
load("//dart/private:dart_analyze_aspect.bzl", "dart_analyze")
load("//dart/private:dart_analyzer_summary.bzl", "dart_analyzer_summary")
load(":summaries_flag_test_lib.bzl", "SUMMARIES_FLAG")

visibility(["//dart/..."])

_ANALYSIS_CONFIG_FLAG = str(Label("//dart:analysis_config"))
_FIX_OUTPUTS_FLAG = str(Label("//dart:analyzer_fix_outputs"))
_TESTING_ASPECT = util.make_testing_aspect([dart_analyze, dart_analyzer_summary])

def _config_transition_impl(_settings, attr):
    return {
        _ANALYSIS_CONFIG_FLAG: str(attr.analysis_config),
        _FIX_OUTPUTS_FLAG: True,
        SUMMARIES_FLAG: attr.summaries,
    }

_config_transition = transition(
    implementation = _config_transition_impl,
    inputs = [],
    outputs = [_ANALYSIS_CONFIG_FLAG, _FIX_OUTPUTS_FLAG, SUMMARIES_FLAG],
)

def _analyzed_report_probe_impl(ctx):
    target = ctx.attr.target[0]
    files = target[OutputGroupInfo].dart_analyze.to_list()
    out = ctx.actions.declare_file(ctx.label.name + ".report.txt")
    ctx.actions.symlink(output = out, target_file = files[0])
    return [DefaultInfo(files = depset([out]))]

_analyzed_report_probe = rule(
    implementation = _analyzed_report_probe_impl,
    attrs = {
        "target": attr.label(
            mandatory = True,
            cfg = _config_transition,
            aspects = [dart_analyze],
        ),
        "analysis_config": attr.label(mandatory = True),
        "summaries": attr.bool(mandatory = True),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)

def _fix_manifest_probe_impl(ctx):
    target = ctx.attr.target[0]
    files = target[OutputGroupInfo].dart_fix_manifest.to_list()
    out = ctx.actions.declare_file(ctx.label.name + ".fix_manifest.json")
    ctx.actions.symlink(output = out, target_file = files[0])
    return [DefaultInfo(files = depset([out]))]

_fix_manifest_probe = rule(
    implementation = _fix_manifest_probe_impl,
    attrs = {
        "target": attr.label(
            mandatory = True,
            cfg = _config_transition,
            aspects = [dart_analyze],
        ),
        "analysis_config": attr.label(mandatory = True),
        "summaries": attr.bool(mandatory = True),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)

def _assert_fatal_flags_test_impl(env, target):
    """Asserts `--fatal-infos` / `--no-fatal-infos` / `--no-fatal-warnings` on `DartAnalyze`."""
    action = env.expect.that_target(target).action_named("DartAnalyze")
    argv = action.actual.argv
    if env.ctx.attr.expect_fatal_infos:
        env.expect.that_collection(argv).contains("--fatal-infos")
        env.expect.that_collection(argv).not_contains("--no-fatal-infos")
    else:
        env.expect.that_collection(argv).contains("--no-fatal-infos")
        env.expect.that_collection(argv).not_contains("--fatal-infos")

    env.expect.that_collection(argv).not_contains("--fatal-warnings")
    if env.ctx.attr.expect_fatal_warnings:
        env.expect.that_collection(argv).not_contains("--no-fatal-warnings")
    else:
        env.expect.that_collection(argv).contains("--no-fatal-warnings")

    input_names = [f.basename for f in action.actual.inputs.to_list()]
    has_runner = len([b for b in input_names if "analyze_runner" in b]) > 0
    env.expect.that_bool(has_runner).equals(env.ctx.attr.expect_stock_runner)

def _fatal_flags_test(
        name,
        target_under_test,
        config_settings,
        expect_fatal_infos,
        expect_fatal_warnings,
        expect_stock_runner):
    analysis_test(
        name = name,
        attr_values = {
            "size": "small",
            "expect_fatal_infos": expect_fatal_infos,
            "expect_fatal_warnings": expect_fatal_warnings,
            "expect_stock_runner": expect_stock_runner,
        },
        attrs = {
            "expect_fatal_infos": attr.bool(mandatory = True),
            "expect_fatal_warnings": attr.bool(mandatory = True),
            "expect_stock_runner": attr.bool(mandatory = True),
        },
        config_settings = config_settings,
        impl = _assert_fatal_flags_test_impl,
        target = target_under_test,
        testing_aspect = _TESTING_ASPECT,
    )

def fatal_severity_test_suite(name):
    """Declares Starlark and report tests for `fatal_infos` and `fatal_warnings`.

    Args:
      name: Name of the generated `test_suite`.
    """
    tests = []

    # 1. Verify `--fatal-infos` / `--no-fatal-infos` / `--no-fatal-warnings`
    # reach `DartAnalyze` across summary, fallback summary, and stock SDK modes,
    # and that the default (`True, True`) preserves the exact existing argv.
    flag_cases = [
        (
            "summary_default",
            "//dart/tests/fatal_severity_fixture:clean_lib",
            "//dart/tests/fatal_severity_fixture:default_config",
            {SUMMARIES_FLAG: True},
            True,
            True,
            False,
        ),
        (
            "summary_no_infos",
            "//dart/tests/fatal_severity_fixture:info_lib",
            "//dart/tests/fatal_severity_fixture:no_fatal_infos_config",
            {SUMMARIES_FLAG: True},
            False,
            True,
            False,
        ),
        (
            "summary_no_warnings",
            "//dart/tests/fatal_severity_fixture:warning_lib",
            "//dart/tests/fatal_severity_fixture:no_fatal_warnings_config",
            {SUMMARIES_FLAG: True},
            False,
            False,
            False,
        ),
        (
            "fallback_default",
            "//dart/tests/fatal_severity_fixture:clean_lib",
            "//dart/tests/fatal_severity_fixture:default_config",
            {SUMMARIES_FLAG: False},
            True,
            True,
            False,
        ),
        (
            "fallback_no_infos",
            "//dart/tests/fatal_severity_fixture:info_lib",
            "//dart/tests/fatal_severity_fixture:no_fatal_infos_config",
            {SUMMARIES_FLAG: False},
            False,
            True,
            False,
        ),
        (
            "fallback_no_warnings",
            "//dart/tests/fatal_severity_fixture:warning_lib",
            "//dart/tests/fatal_severity_fixture:no_fatal_warnings_config",
            {SUMMARIES_FLAG: False},
            False,
            False,
            False,
        ),
        (
            "stock_3_12_default",
            "//dart/tests/fatal_severity_fixture:clean_lib",
            "//dart/tests/fatal_severity_fixture:default_config",
            {
                "//command_line_option:extra_toolchains": [
                    str(Label("//dart/tests:synthetic_3_12_exec_toolchain")),
                    str(Label("//dart/tests:synthetic_3_12_target_toolchain")),
                ],
            },
            True,
            True,
            True,
        ),
        (
            "stock_3_12_no_infos",
            "//dart/tests/fatal_severity_fixture:info_lib",
            "//dart/tests/fatal_severity_fixture:no_fatal_infos_config",
            {
                "//command_line_option:extra_toolchains": [
                    str(Label("//dart/tests:synthetic_3_12_exec_toolchain")),
                    str(Label("//dart/tests:synthetic_3_12_target_toolchain")),
                ],
            },
            False,
            True,
            True,
        ),
        (
            "stock_3_12_no_warnings",
            "//dart/tests/fatal_severity_fixture:warning_lib",
            "//dart/tests/fatal_severity_fixture:no_fatal_warnings_config",
            {
                "//command_line_option:extra_toolchains": [
                    str(Label("//dart/tests:synthetic_3_12_exec_toolchain")),
                    str(Label("//dart/tests:synthetic_3_12_target_toolchain")),
                ],
            },
            False,
            False,
            True,
        ),
        (
            "stock_embedder_no_warnings",
            "//dart/tests/analyzer_summary_fixture/flutter/yaml_only:yaml_only",
            "//dart/tests/fatal_severity_fixture:no_fatal_warnings_config",
            {SUMMARIES_FLAG: True},
            False,
            False,
            True,
        ),
    ]
    for suffix, target, config, extra_settings, exp_infos, exp_warnings, exp_stock in flag_cases:
        settings = dict(extra_settings)
        settings[_ANALYSIS_CONFIG_FLAG] = str(Label(config))
        test_name = name + "_" + suffix + "_test"
        _fatal_flags_test(
            name = test_name,
            config_settings = settings,
            expect_fatal_infos = exp_infos,
            expect_fatal_warnings = exp_warnings,
            expect_stock_runner = exp_stock,
            target_under_test = target,
        )
        tests.append(":" + test_name)

    # 2. Build real `.analyzed` report files from `dart_analyze` output group
    # in both summary mode and fallback full-source mode, plus `dart_fix`
    # manifest under `fatal_infos = False, fatal_warnings = False`.
    report_probes = [
        ("clean", "//dart/tests/fatal_severity_fixture:clean_lib", "//dart/tests/fatal_severity_fixture:no_fatal_infos_config"),
        ("info_only", "//dart/tests/fatal_severity_fixture:info_lib", "//dart/tests/fatal_severity_fixture:no_fatal_infos_config"),
        ("override_info", "//dart/tests/fatal_severity_fixture/override:override_info_lib", "//dart/tests/fatal_severity_fixture:no_fatal_infos_config"),
        ("warn_and_info", "//dart/tests/fatal_severity_fixture:warning_lib", "//dart/tests/fatal_severity_fixture:no_fatal_warnings_config"),
        ("override_warn", "//dart/tests/fatal_severity_fixture/override:override_warn_lib", "//dart/tests/fatal_severity_fixture:no_fatal_warnings_config"),
        ("baselined", "//dart/tests/fatal_severity_fixture:baselined_lib", "//dart/tests/fatal_severity_fixture:no_fatal_warnings_baseline_config"),
    ]
    probe_targets = []
    probe_args = []
    for mode_label, summaries in [("summary", True), ("fallback", False)]:
        for case_name, target, config in report_probes:
            probe_name = "%s_%s_%s_probe" % (name, mode_label, case_name)
            _analyzed_report_probe(
                name = probe_name,
                analysis_config = config,
                summaries = summaries,
                tags = ["manual"],
                target = target,
            )
            probe_targets.append(":" + probe_name)
            probe_args.append("%s_%s=$(rlocationpath :%s)" % (mode_label, case_name, probe_name))

    fix_probe_name = "%s_fix_manifest_probe" % name
    _fix_manifest_probe(
        name = fix_probe_name,
        analysis_config = "//dart/tests/fatal_severity_fixture:no_fatal_warnings_config",
        summaries = True,
        tags = ["manual"],
        target = "//dart/tests/fatal_severity_fixture:fixable_lib",
    )
    probe_targets.append(":" + fix_probe_name)
    probe_args.append("fix_manifest=$(rlocationpath :%s)" % fix_probe_name)

    report_test_name = name + "_report_test"
    dart_test(
        name = report_test_name,
        size = "small",
        args = probe_args,
        data = probe_targets,
        main = "fatal_severity_report_test.dart",
        deps = [
            "//dart/runfiles",
            "@ext_pub_deps//:test",
        ],
    )
    tests.append(":" + report_test_name)

    native.test_suite(name = name, tests = tests)
