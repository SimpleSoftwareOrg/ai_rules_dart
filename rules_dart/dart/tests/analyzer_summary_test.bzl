"""Tests of analyzer-summary mode: covered packages, mode selection, and gate.

`dart_analyze`'s summary mode analyzes a target from summaries only when every
package in its closure is covered (`_summaries_ready`). A package is covered
when a summary covers it. An opaque `srcs_dir` library has no summary, so its
package must be left uncovered; otherwise a dependent would be analyzed against
a summary that does not exist.

Flutter's `sky_engine` (`lib/_embedder.yaml`) builds an embedder SDK summary
that adds `dart:ui` to the SDK summary, so `sky_engine` and the targets above it
are covered and analyzed from summaries. A non-`sky_engine` package with a
`lib/_embedder.yaml` has no embedder SDK summary, so its closure is analyzed
from source.

The summary and mode tests set `//dart:analyzer_summaries` explicitly where
they need it, and `default_mode_test` leaves it at its default, so the default
is itself tested. The version gate is a function, tested directly.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:util.bzl", "util")
load("//dart/private:dart_analyze_aspect.bzl", "DartAnalysisModeInfo", "dart_analyze")
load(
    "//dart/private:dart_analyzer_summary.bzl",
    "DartAnalyzerSummaryInfo",
    "analyzer_summaries_supported",
    "dart_analyzer_summary",
)
load(":small_suite.bzl", "small_unittest_suite")
load(
    ":summaries_flag_test_lib.bzl",
    "SUMMARIES_FLAG",
    "effective_summaries_expected",
    "summaries_flag_test_kwargs",
)

visibility(["//dart/..."])

SPLIT_FLAG = str(Label("//dart:analyzer_split_summaries"))

_CLOSURE_TESTING_ASPECT = util.make_testing_aspect([dart_analyze, dart_analyzer_summary])

def _input_ending(action, suffix):
    """Returns the single input of [action] whose basename ends in [suffix]."""
    found = [
        f
        for f in action.actual.inputs.to_list()
        if f.basename.endswith(suffix)
    ]
    if len(found) != 1:
        fail("expected one input ending %s, got %s" % (
            suffix,
            [f.basename for f in action.actual.inputs.to_list()],
        ))
    return found[0]

def _flag_values(argv, flag):
    return [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == flag]

def _closure_files_test_impl(env, target):
    """Checks closure inputs live in files, not the command line, and only analyze keeps --layout-closure."""
    subject = env.expect.that_target(target)

    summary = subject.action_named("DartAnalyzerSummary")
    summary_argv = summary.actual.argv
    summary_closure = _input_ending(summary, ".summary.closure")
    env.expect.that_collection(
        _flag_values(summary_argv, "--closure-file"),
    ).contains_exactly([summary_closure.path])
    env.expect.that_collection(summary_argv).not_contains("--summary")
    for name in env.ctx.attr.closure_packages:
        env.expect.that_bool(
            any([
                arg.split("\t")[0] == name
                for arg in _flag_values(summary_argv, "--package-record")
            ]),
        ).equals(False)
    env.expect.that_bool(
        any([
            arg.split("\t")[0] == env.ctx.attr.own_package
            for arg in _flag_values(summary_argv, "--package-record")
        ]),
    ).equals(True)
    summary_content = subject.action_generating(
        summary_closure.short_path,
    ).content()
    summary_content.contains("--summary")
    for name in env.ctx.attr.closure_packages:
        summary_content.contains("\n%s\t" % name)

    analyze = subject.action_named("DartAnalyze")
    analyze_argv = analyze.actual.argv
    analyze_closure = _input_ending(analyze, ".analyze.closure")
    layout_closure = _input_ending(analyze, ".summary.closure.layout")
    layout_manifest = _input_ending(analyze, ".summary.layout")
    env.expect.that_collection(
        _flag_values(analyze_argv, "--closure-file"),
    ).contains_exactly([analyze_closure.path])
    env.expect.that_collection(
        _flag_values(analyze_argv, "--layout-closure"),
    ).contains_exactly([layout_closure.path])
    env.expect.that_collection(analyze_argv).not_contains("--summary")
    analyze_content = subject.action_generating(
        analyze_closure.short_path,
    ).content()
    analyze_content.contains("--summary")
    analyze_content.contains(env.ctx.attr.closure_packages[0])
    layout_closure_content = subject.action_generating(
        layout_closure.short_path,
    ).content()
    layout_manifest_content = subject.action_generating(
        layout_manifest.short_path,
    ).actual.content
    for name in env.ctx.attr.closure_packages:
        layout_closure_content.contains("pkg\t%s\t" % name)
        env.expect.that_bool(
            ("pkg\t%s\t" % name) in layout_manifest_content,
        ).equals(False)
    env.expect.that_bool(
        ("pkg\t%s\t" % env.ctx.attr.own_package) in layout_manifest_content,
    ).equals(True)

    format_action = subject.action_named("DartFormat")
    env.expect.that_collection(format_action.actual.argv).not_contains("--layout-closure")
    env.expect.that_collection([
        f.basename
        for f in format_action.actual.inputs.to_list()
        if f.basename.endswith(".closure.layout")
    ]).contains_exactly([])

    fix_action = subject.action_named("DartFix")
    env.expect.that_collection(fix_action.actual.argv).not_contains("--layout-closure")
    env.expect.that_collection([
        f.basename
        for f in fix_action.actual.inputs.to_list()
        if f.basename.endswith(".closure.layout")
    ]).contains_exactly([])

def closure_files_test(name, target, closure_packages, own_package):
    """Tests closure files of summary and analyze actions and the runners without --layout-closure.

    Args:
      name: Name of the test.
      target: A `dart_library` analyzed from summaries with a dependency package.
      closure_packages: Package names of its closure that are not its own.
      own_package: Package name of the target itself.
    """
    analysis_test(
        name = name,
        impl = _closure_files_test_impl,
        attr_values = {
            "closure_packages": closure_packages,
            "own_package": own_package,
            "size": "small",
        },
        attrs = {
            "closure_packages": attr.string_list(),
            "own_package": attr.string(),
        },
        config_settings = {SUMMARIES_FLAG: True},
        target = target,
        testing_aspect = _CLOSURE_TESTING_ASPECT,
    )

def _summary_packages_test_impl(ctx):
    """Checks which package names are covered by `DartAnalyzerSummaryInfo`."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    covered = [k.split("|")[0] for k in target[DartAnalyzerSummaryInfo].packages.to_list()]
    for name in ctx.attr.expect_covered:
        asserts.true(
            env,
            name in covered,
            "%s: package %s is not covered; covered: %s" % (target.label, name, covered),
        )
    for name in ctx.attr.expect_uncovered:
        asserts.false(
            env,
            name in covered,
            "%s: package %s is covered, but it has no summary; covered: %s" % (target.label, name, covered),
        )
    return analysistest.end(env)

summary_packages_test = analysistest.make(
    _summary_packages_test_impl,
    attrs = {
        "expect_covered": attr.string_list(
            doc = "Package names expected in `DartAnalyzerSummaryInfo.packages`.",
        ),
        "expect_uncovered": attr.string_list(
            doc = "Package names expected absent from `DartAnalyzerSummaryInfo.packages`.",
        ),
    },
    config_settings = {SUMMARIES_FLAG: True},
    extra_target_under_test_aspects = [dart_analyzer_summary],
)

def _summary_file_test_impl(ctx):
    """Checks whether `target_under_test` produces a summary of its own."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    summary = target[DartAnalyzerSummaryInfo].summary
    has_summary = summary != None
    asserts.equals(
        env,
        ctx.attr.expect_summary,
        has_summary,
        "%s: whether the target builds a summary of its own" % target.label,
    )
    digest = target[DartAnalyzerSummaryInfo].digest
    asserts.equals(
        env,
        has_summary,
        digest != None,
        "%s: a target with a summary has a digest of it, and one without has none" % target.label,
    )
    if has_summary and digest != None:
        asserts.true(
            env,
            digest.basename.endswith(".summary.digest"),
            "%s: the digest is named `<name>.summary.digest`, got %s" % (target.label, digest.basename),
        )

        asserts.equals(
            env,
            summary.dirname,
            digest.dirname,
            "%s: the digest sits beside the summary it digests" % target.label,
        )
    checks = depset([summary] if summary != None else [])
    return analysistest.end(env) + [OutputGroupInfo(_validation = checks, dart_analyze = checks)]

# Whether a target builds a summary of its own.
summary_file_test = analysistest.make(
    _summary_file_test_impl,
    attrs = {
        "expect_summary": attr.bool(
            doc = "Whether `DartAnalyzerSummaryInfo.summary` must be non-None.",
            mandatory = True,
        ),
    },
    config_settings = {SUMMARIES_FLAG: True},
    extra_target_under_test_aspects = [dart_analyzer_summary],
)

# The same, with `//dart:analyzer_split_summaries` on.
split_summary_file_test = analysistest.make(
    _summary_file_test_impl,
    attrs = {
        "expect_summary": attr.bool(
            doc = "Whether `DartAnalyzerSummaryInfo.summary` must be non-None.",
            mandatory = True,
        ),
    },
    config_settings = {SUMMARIES_FLAG: True, SPLIT_FLAG: True},
    extra_target_under_test_aspects = [dart_analyzer_summary],
)

def _analysis_mode_test_impl(ctx):
    """Checks `DartAnalysisModeInfo.summaries` against the expected mode."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    expected = effective_summaries_expected(ctx)
    asserts.equals(
        env,
        expected,
        target[DartAnalysisModeInfo].summaries,
        "%s: whether `dart_analyze` read dependency summaries" % target.label,
    )
    groups = target[OutputGroupInfo] if OutputGroupInfo in target else None
    checks = depset(transitive = [
        getattr(groups, g)
        for g in ["dart_analyze", "dart_format"]
        if groups != None and hasattr(groups, g)
    ])
    return analysistest.end(env) + [OutputGroupInfo(_validation = checks, dart_analyze = checks)]

def _analysis_mode_test(flag, use_flag = False):
    """Returns an analysis-mode test whose `//dart:analyzer_summaries` is `flag`, or the default for None."""
    return analysistest.make(
        _analysis_mode_test_impl,
        **summaries_flag_test_kwargs(flag, dart_analyze, use_flag)
    )

# The mode `dart_analyze` checks a target in, with the flag at its default, on,
# and off. The default is the one a user gets, so it is the one that must be on;
# when a command line overrides it, the test follows the effective value.
default_mode_test = _analysis_mode_test(None, use_flag = True)
summaries_on_mode_test = _analysis_mode_test(True)
summaries_off_mode_test = _analysis_mode_test(False)

_split_mode_kwargs = summaries_flag_test_kwargs(True, dart_analyze)
_split_mode_kwargs["config_settings"] = {SUMMARIES_FLAG: True, SPLIT_FLAG: True}

# With `//dart:analyzer_split_summaries` on as well.
split_summaries_mode_test = analysistest.make(_analysis_mode_test_impl, **_split_mode_kwargs)

def _version_gate_test_impl(ctx):
    """Verifies `analyzer_summaries_supported` across SDK version strings."""
    env = unittest.begin(ctx)
    for version, expected in [
        ("3.11.0", False),
        ("3.12.2", False),
        ("3.12.9", False),
        ("3.13.0", True),
        ("3.13.5", True),
        ("3.13.5-dev.1.0", True),
        ("3.14.0", True),
        ("3.14.0-1.0.dev", True),
        ("3.14.2", True),
        ("3.15.0", False),
        ("3.15.0-1.0.dev", False),
        ("4.0.0", False),
        ("", False),
        ("3", False),
        ("latest", False),
    ]:
        asserts.equals(
            env,
            expected,
            analyzer_summaries_supported(version),
            "analyzer_summaries_supported(%r)" % version,
        )
    return unittest.end(env)

_version_gate_test = unittest.make(_version_gate_test_impl)

def analyzer_summary_test_suite(name):
    """Declares the unit tests of the summary-mode version gate.

    Args:
      name: Name of the generated `test_suite`.
    """
    small_unittest_suite(name, _version_gate_test)
