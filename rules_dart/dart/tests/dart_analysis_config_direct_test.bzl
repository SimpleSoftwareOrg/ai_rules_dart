"""Direct `rules_testing` tests for `dart_analysis_config`.

The rule registers an action only when it has a `baseline`: the validation of
that file. Without one it just validates and collects the listed options, so
there are two tests. The first pins what a baseline-less config publishes: the
options file and its packages, the staged ruleset files, no baseline and no
default output. The second adds a baseline and pins the same providers together
with the validation action: its flags, and the baseline and tool it reads.
"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:truth.bzl", "matching", "subjects")
load("//dart:defs.bzl", "dart_analysis_config", "dart_analysis_options", "dart_library")
load("//dart/private:dart_analyze_aspect.bzl", "DartAnalysisConfigInfo")
load(":analyze_test.bzl", "config_refused_test")
load(":truth_helpers.bzl", "action_of", "expect_inputs", "package_names", "provider_of", "short_path_subject", "short_paths")

visibility(["//dart/..."])

_ATTRS = {
    "options_files": short_paths,
    "format_options_files": short_paths,
    "packages": package_names,
    "files": short_paths,
    "baseline": short_path_subject,
    "ignore_plugins": subjects.bool,
    "fatal_plugins": subjects.bool,
    "fatal_infos": subjects.bool,
    "fatal_warnings": subjects.bool,
}

def _expect_collected(
        env,
        target,
        config_name,
        baseline,
        ignore_plugins = False,
        fatal_plugins = False,
        fatal_infos = True,
        fatal_warnings = True):
    """Asserts the options, packages, format stand-ins, baseline and flags a config collected."""
    config = provider_of(env, target, DartAnalysisConfigInfo, "DartAnalysisConfigInfo", _ATTRS)
    config.options_files().contains_exactly(["dart/tests/direct_options/analysis_options.yaml"])
    config.format_options_files().contains_exactly([
        "dart/tests/%s.format_options/dart/tests/direct_options/analysis_options.yaml" % config_name,
    ])
    config.packages().contains_exactly(["direct_ruleset"])
    config.files().contains_exactly(["dart/tests/lib/direct_model.dart"])
    config.baseline().equals(baseline)
    config.ignore_plugins().equals(ignore_plugins)
    config.fatal_plugins().equals(fatal_plugins)
    config.fatal_infos().equals(fatal_infos)
    config.fatal_warnings().equals(fatal_warnings)
    action = action_of(env, target, "DartFormatOptions")
    action.argv().contains_at_least(["--format-options"])
    expect_inputs(action, ["dart/tests/direct_options/analysis_options.yaml", "*format_runner*"])
    env.expect.that_depset_of_files(action.actual.outputs).contains_exactly([
        "dart/tests/%s.format_options/dart/tests/direct_options/analysis_options.yaml" % config_name,
    ])

def _dart_analysis_config_test(env, target):
    """Asserts a baseline-less `dart_analysis_config` publishes collected options and stand-ins."""
    _expect_collected(env, target, "dart_analysis_config_direct_subject", "")
    env.expect.that_target(target).default_outputs().contains_exactly([])

def _dart_analysis_config_ignore_plugins_test(env, target):
    """Asserts `ignore_plugins = True` is published on `DartAnalysisConfigInfo`."""
    _expect_collected(env, target, "dart_analysis_config_direct_ignore_plugins_subject", "", ignore_plugins = True)

def _dart_analysis_config_fatal_plugins_test(env, target):
    """Asserts `fatal_plugins = True` is published on `DartAnalysisConfigInfo`."""
    _expect_collected(env, target, "dart_analysis_config_direct_fatal_plugins_subject", "", fatal_plugins = True)

def _dart_analysis_config_no_fatal_infos_test(env, target):
    """Asserts `fatal_infos = False` is published on `DartAnalysisConfigInfo`."""
    _expect_collected(env, target, "dart_analysis_config_direct_no_fatal_infos_subject", "", fatal_infos = False)

def _dart_analysis_config_no_fatal_warnings_test(env, target):
    """Asserts `fatal_infos = False, fatal_warnings = False` is published on `DartAnalysisConfigInfo`."""
    _expect_collected(
        env,
        target,
        "dart_analysis_config_direct_no_fatal_warnings_subject",
        "",
        fatal_infos = False,
        fatal_warnings = False,
    )

def _dart_analysis_config_baseline_test(env, target):
    """Asserts the providers and actions of a config with a baseline."""
    _expect_collected(
        env,
        target,
        "dart_analysis_config_direct_baseline_subject",
        "dart/tests/direct_options/analysis_baseline.json",
    )
    env.expect.that_target(target).default_outputs().contains_predicate(
        matching.file_basename_contains(".baseline.json"),
    )
    action = action_of(env, target, "DartBaselineValidate")
    action.argv().contains_at_least(["--validate-only", "--config", "--baseline", "--out"])
    action.argv().contains_predicate(matching.str_endswith("direct_options/analysis_baseline.json"))
    expect_inputs(action, ["dart/tests/direct_options/analysis_baseline.json", "*baseline_slice*"])

def _dart_analysis_config_empty_test(env, target):
    """Asserts an empty `dart_analysis_config` emits no `DartFormatOptions` action."""
    config = provider_of(env, target, DartAnalysisConfigInfo, "DartAnalysisConfigInfo", _ATTRS)
    config.options_files().contains_exactly([])
    config.format_options_files().contains_exactly([])
    config.packages().contains_exactly([])
    config.files().contains_exactly([])
    config.baseline().equals("")
    env.expect.that_collection([a.mnemonic for a in target.actions]).contains_exactly([])

def dart_analysis_config_direct_test_suite(name):
    """Declares the direct tests of `dart_analysis_config`.

    Args:
      name: Name of the generated `test_suite`.
    """
    dart_library(
        name = name + "_ruleset",
        srcs = [":lib/direct_model.dart"],
        package_name = "direct_ruleset",
        tags = ["manual"],
    )
    dart_analysis_options(
        name = name + "_options",
        src = ":direct_options/analysis_options.yaml",
        tags = ["manual"],
        deps = [":" + name + "_ruleset"],
    )
    dart_analysis_config(
        name = name + "_subject",
        options = [":" + name + "_options"],
        tags = ["manual"],
    )
    dart_analysis_config(
        name = name + "_ignore_plugins_subject",
        ignore_plugins = True,
        options = [":" + name + "_options"],
        tags = ["manual"],
    )
    dart_analysis_config(
        name = name + "_fatal_plugins_subject",
        fatal_plugins = True,
        options = [":" + name + "_options"],
        tags = ["manual"],
    )
    dart_analysis_config(
        name = name + "_both_plugins_subject",
        fatal_plugins = True,
        ignore_plugins = True,
        options = [":" + name + "_options"],
        tags = ["manual"],
    )
    dart_analysis_config(
        name = name + "_no_fatal_infos_subject",
        fatal_infos = False,
        options = [":" + name + "_options"],
        tags = ["manual"],
    )
    dart_analysis_config(
        name = name + "_no_fatal_warnings_subject",
        fatal_infos = False,
        fatal_warnings = False,
        options = [":" + name + "_options"],
        tags = ["manual"],
    )
    dart_analysis_config(
        name = name + "_invalid_fatal_combo_subject",
        fatal_infos = True,
        fatal_warnings = False,
        options = [":" + name + "_options"],
        tags = ["manual"],
    )
    dart_analysis_config(
        name = name + "_baseline_subject",
        baseline = ":direct_options/analysis_baseline.json",
        options = [":" + name + "_options"],
        tags = ["manual"],
    )
    dart_analysis_config(
        name = name + "_empty_subject",
        tags = ["manual"],
    )
    analysis_test(
        name = name + "_test",
        attr_values = {"size": "small"},
        impl = _dart_analysis_config_test,
        target = ":" + name + "_subject",
    )
    analysis_test(
        name = name + "_ignore_plugins_test",
        attr_values = {"size": "small"},
        impl = _dart_analysis_config_ignore_plugins_test,
        target = ":" + name + "_ignore_plugins_subject",
    )
    analysis_test(
        name = name + "_fatal_plugins_test",
        attr_values = {"size": "small"},
        impl = _dart_analysis_config_fatal_plugins_test,
        target = ":" + name + "_fatal_plugins_subject",
    )
    config_refused_test(
        name = name + "_both_plugins_refused_test",
        size = "small",
        message = "cannot both be True",
        target_under_test = ":" + name + "_both_plugins_subject",
    )
    analysis_test(
        name = name + "_no_fatal_infos_test",
        attr_values = {"size": "small"},
        impl = _dart_analysis_config_no_fatal_infos_test,
        target = ":" + name + "_no_fatal_infos_subject",
    )
    analysis_test(
        name = name + "_no_fatal_warnings_test",
        attr_values = {"size": "small"},
        impl = _dart_analysis_config_no_fatal_warnings_test,
        target = ":" + name + "_no_fatal_warnings_subject",
    )
    config_refused_test(
        name = name + "_invalid_fatal_combo_refused_test",
        size = "small",
        message = "cannot be True when `fatal_warnings` is False",
        target_under_test = ":" + name + "_invalid_fatal_combo_subject",
    )
    analysis_test(
        name = name + "_baseline_test",
        attr_values = {"size": "small"},
        impl = _dart_analysis_config_baseline_test,
        target = ":" + name + "_baseline_subject",
    )
    analysis_test(
        name = name + "_empty_test",
        attr_values = {"size": "small"},
        impl = _dart_analysis_config_empty_test,
        target = ":" + name + "_empty_subject",
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_test",
            ":" + name + "_ignore_plugins_test",
            ":" + name + "_fatal_plugins_test",
            ":" + name + "_both_plugins_refused_test",
            ":" + name + "_no_fatal_infos_test",
            ":" + name + "_no_fatal_warnings_test",
            ":" + name + "_invalid_fatal_combo_refused_test",
            ":" + name + "_baseline_test",
            ":" + name + "_empty_test",
        ],
    )
