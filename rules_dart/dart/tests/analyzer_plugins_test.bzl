"""Bazel-level tests for analyzer plugin warnings and `dart_analysis_config` flags.

Covers all three analysis paths:
1. Summary mode (`//dart:analyzer_summaries=True`, `analyzer_summary`).
2. Full-source worker fallback (`//dart:analyzer_summaries=False`,
   `dart_analyze_summary_fallback.bzl`).
3. Stock SDK fallback (`analyze_runner` on SDKs < 3.13 / > 3.14 or closures
   with an unbacked `_embedder.yaml`).

For summary mode and fallback summary mode, `_analyzed_report_probe` transitions
`//dart:analysis_config` and `//dart:analyzer_summaries` and collects the real
`dart_analyze` output group file (`.analyzed`), which
`analyzer_plugins_report_test.dart` reads directly from runfiles.
"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:util.bzl", "util")
load("//dart:defs.bzl", "dart_test")
load("//dart/private:dart_analyze_aspect.bzl", "dart_analyze")
load("//dart/private:dart_analyzer_summary.bzl", "dart_analyzer_summary")
load(":summaries_flag_test_lib.bzl", "SUMMARIES_FLAG")

visibility(["//dart/..."])

_ANALYSIS_CONFIG_FLAG = str(Label("//dart:analysis_config"))
_TESTING_ASPECT = util.make_testing_aspect([dart_analyze, dart_analyzer_summary])

def _config_transition_impl(_settings, attr):
    return {
        _ANALYSIS_CONFIG_FLAG: str(attr.analysis_config),
        SUMMARIES_FLAG: attr.summaries,
    }

_config_transition = transition(
    implementation = _config_transition_impl,
    inputs = [],
    outputs = [_ANALYSIS_CONFIG_FLAG, SUMMARIES_FLAG],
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

def _assert_plugin_flags_test_impl(env, target):
    """Asserts the `--ignore-plugins` and `--fatal-plugins` flags on `DartAnalyze`."""
    action = env.expect.that_target(target).action_named("DartAnalyze")
    argv = action.actual.argv
    if env.ctx.attr.expect_ignore:
        env.expect.that_collection(argv).contains("--ignore-plugins")
    else:
        env.expect.that_collection(argv).not_contains("--ignore-plugins")
    if env.ctx.attr.expect_fatal:
        env.expect.that_collection(argv).contains("--fatal-plugins")
    else:
        env.expect.that_collection(argv).not_contains("--fatal-plugins")

    input_names = [f.basename for f in action.actual.inputs.to_list()]
    has_runner = len([b for b in input_names if "analyze_runner" in b]) > 0
    env.expect.that_bool(has_runner).equals(env.ctx.attr.expect_stock_runner)

def _plugin_flags_test(
        name,
        target_under_test,
        config_settings,
        expect_ignore,
        expect_fatal,
        expect_stock_runner):
    analysis_test(
        name = name,
        attr_values = {
            "size": "small",
            "expect_ignore": expect_ignore,
            "expect_fatal": expect_fatal,
            "expect_stock_runner": expect_stock_runner,
        },
        attrs = {
            "expect_ignore": attr.bool(mandatory = True),
            "expect_fatal": attr.bool(mandatory = True),
            "expect_stock_runner": attr.bool(mandatory = True),
        },
        config_settings = config_settings,
        impl = _assert_plugin_flags_test_impl,
        target = target_under_test,
        testing_aspect = _TESTING_ASPECT,
    )

def analyzer_plugins_test_suite(name):
    """Declares Bazel aspect and report tests for analyzer plugin warnings.

    Args:
      name: Name of the generated `test_suite`.
    """
    tests = []

    # 1. Verify `--ignore-plugins` and `--fatal-plugins` flags reach `DartAnalyze`
    # across summary mode, fallback summary mode, and stock SDK fallback.
    flag_cases = [
        (
            "summary_default",
            "//dart/tests/analyzer_plugins_fixture/top:top_lib",
            "//dart/tests/analyzer_plugins_fixture:top_config",
            {SUMMARIES_FLAG: True},
            False,
            False,
            False,
        ),
        (
            "summary_ignore",
            "//dart/tests/analyzer_plugins_fixture/top:top_lib",
            "//dart/tests/analyzer_plugins_fixture:top_ignore_config",
            {SUMMARIES_FLAG: True},
            True,
            False,
            False,
        ),
        (
            "summary_fatal",
            "//dart/tests/analyzer_plugins_fixture/top:top_lib",
            "//dart/tests/analyzer_plugins_fixture:top_fatal_config",
            {SUMMARIES_FLAG: True},
            False,
            True,
            False,
        ),
        (
            "fallback_summary_ignore",
            "//dart/tests/analyzer_plugins_fixture/top:top_lib",
            "//dart/tests/analyzer_plugins_fixture:top_ignore_config",
            {SUMMARIES_FLAG: False},
            True,
            False,
            False,
        ),
        (
            "fallback_summary_fatal",
            "//dart/tests/analyzer_plugins_fixture/top:top_lib",
            "//dart/tests/analyzer_plugins_fixture:top_fatal_config",
            {SUMMARIES_FLAG: False},
            False,
            True,
            False,
        ),
        (
            "stock_3_12_ignore",
            "//dart/tests/analyzer_plugins_fixture/top:top_lib",
            "//dart/tests/analyzer_plugins_fixture:top_ignore_config",
            {
                "//command_line_option:extra_toolchains": [
                    str(Label("//dart/tests:synthetic_3_12_exec_toolchain")),
                    str(Label("//dart/tests:synthetic_3_12_target_toolchain")),
                ],
            },
            True,
            False,
            True,
        ),
        (
            "stock_3_12_fatal",
            "//dart/tests/analyzer_plugins_fixture/top:top_lib",
            "//dart/tests/analyzer_plugins_fixture:top_fatal_config",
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
            "stock_embedder_fatal",
            "//dart/tests/analyzer_summary_fixture/flutter/yaml_only:yaml_only",
            "//dart/tests/analyzer_plugins_fixture:top_fatal_config",
            {SUMMARIES_FLAG: True},
            False,
            True,
            True,
        ),
    ]
    for suffix, target, config, extra_settings, exp_ignore, exp_fatal, exp_stock in flag_cases:
        settings = dict(extra_settings)
        settings[_ANALYSIS_CONFIG_FLAG] = str(Label(config))
        test_name = name + "_" + suffix + "_test"
        _plugin_flags_test(
            name = test_name,
            config_settings = settings,
            expect_fatal = exp_fatal,
            expect_ignore = exp_ignore,
            expect_stock_runner = exp_stock,
            target_under_test = target,
        )
        tests.append(":" + test_name)

    # 2. Build real `.analyzed` report files from `dart_analyze` output group
    # in both summary mode and fallback full-source mode, and verify contents.
    report_probes = [
        ("top", "//dart/tests/analyzer_plugins_fixture/top:top_lib", "//dart/tests/analyzer_plugins_fixture:top_config"),
        ("top_ignore", "//dart/tests/analyzer_plugins_fixture/top:top_lib", "//dart/tests/analyzer_plugins_fixture:top_ignore_config"),
        ("rel_include", "//dart/tests/analyzer_plugins_fixture/rel_include:rel_include_lib", "//dart/tests/analyzer_plugins_fixture:rel_include_config"),
        ("empty_val", "//dart/tests/analyzer_plugins_fixture/empty_val:empty_val_lib", "//dart/tests/analyzer_plugins_fixture:quiet_cases_config"),
        ("empty_map", "//dart/tests/analyzer_plugins_fixture/empty_map:empty_map_lib", "//dart/tests/analyzer_plugins_fixture:quiet_cases_config"),
        ("legacy", "//dart/tests/analyzer_plugins_fixture/legacy:legacy_lib", "//dart/tests/analyzer_plugins_fixture:quiet_cases_config"),
        ("clean", "//dart/tests/analyzer_plugins_fixture/clean:clean_lib", "//dart/tests/analyzer_plugins_fixture:quiet_cases_config"),
        ("uses_unlisted", "//dart/tests/analyzer_plugins_fixture/uses_unlisted:uses_unlisted_lib", "//dart/tests/analyzer_plugins_fixture:quiet_cases_config"),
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

    report_test_name = name + "_report_test"
    dart_test(
        name = report_test_name,
        size = "small",
        args = probe_args,
        data = probe_targets,
        main = "analyzer_plugins_report_test.dart",
        deps = [
            "//dart/runfiles",
            "@ext_pub_deps//:test",
        ],
    )
    tests.append(":" + report_test_name)

    native.test_suite(name = name, tests = tests)
