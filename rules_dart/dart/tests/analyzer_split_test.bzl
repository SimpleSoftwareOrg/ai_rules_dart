"""Tests of the `DartAnalyze` inputs of a target of a split package.

With `//dart:analyzer_split_summaries` on, a library that only adds files to a
package its dependency covers is analyzed against that dependency's summary.
What decides the cost of its analysis is what the action reads, so these tests
look at the action's inputs, not only at the mode `DartAnalysisModeInfo` states.
"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:util.bzl", "util")
load("//dart/private:dart_analyze_aspect.bzl", "DartAnalysisModeInfo", "dart_analyze")
load("//dart/private:dart_analyzer_summary.bzl", "dart_analyzer_summary")
load(":analyzer_summary_test.bzl", "SPLIT_FLAG")
load(":summaries_flag_test_lib.bzl", "SUMMARIES_FLAG")

visibility(["//dart/..."])

_TESTING_ASPECT = util.make_testing_aspect([dart_analyze, dart_analyzer_summary])

# The root of the fixtures. A file of this repository outside it belongs to the
# repository's `analysis_config`, whose rulesets every analysis stages.
_FIXTURES = "dart/tests/analyzer_summary_fixture/"

def _staged_dart(action):
    """Basenames of the `.dart` inputs that are a fixture's or a pub package's, not the SDK's."""
    return [
        f.basename
        for f in action.actual.inputs.to_list()
        if f.extension == "dart" and "+dart+" not in f.path and
           (f.short_path.startswith(_FIXTURES) or f.short_path.startswith("../"))
    ]

def _summary_mode_test_impl(env, target):
    """Asserts that the analysis stages the target's own file and the siblings' summaries."""
    action = env.expect.that_target(target).action_named("DartAnalyze")
    env.expect.that_collection(_staged_dart(action)).contains_exactly([env.ctx.attr.own_file])
    env.expect.that_collection(
        [f.basename for f in action.actual.inputs.to_list() if f.extension == "sum"],
    ).contains_at_least([
        sibling + ".dart_analyzer_summary.sum"
        for sibling in env.ctx.attr.sibling_summaries
    ])
    env.expect.that_bool(target[DartAnalysisModeInfo].summaries).equals(True)
    unused = [
        f
        for f in action.actual.outputs.to_list()
        if f.basename.endswith(".analyzed.unused_inputs")
    ]
    env.expect.that_int(len(unused)).equals(1)

def _source_mode_test_impl(env, target):
    """Asserts that the analysis stages its closure and reads no dependency's summary."""
    action = env.expect.that_target(target).action_named("DartAnalyze")
    env.expect.that_collection(_staged_dart(action)).contains_at_least(env.ctx.attr.sources)
    env.expect.that_collection([
        f.basename
        for f in action.actual.inputs.to_list()
        if f.basename.endswith(".dart_analyzer_summary.sum")
    ]).contains_exactly([])
    env.expect.that_bool(target[DartAnalysisModeInfo].summaries).equals(False)

def split_summary_mode_test(name, target, own_file, sibling_summaries):
    """Tests that a target is analyzed against its siblings' summaries, with the split flag on.

    Args:
      name: Name of the test.
      target: The `dart_library` to analyze.
      own_file: Basename of its one source, the only `.dart` file its analysis may stage.
      sibling_summaries: Names of the targets of its package whose summaries it must read.
    """
    analysis_test(
        name = name,
        impl = _summary_mode_test_impl,
        attr_values = {
            "own_file": own_file,
            "sibling_summaries": sibling_summaries,
            "size": "small",
        },
        attrs = {
            "own_file": attr.string(),
            "sibling_summaries": attr.string_list(),
        },
        config_settings = {
            SPLIT_FLAG: True,
            SUMMARIES_FLAG: True,
        },
        target = target,
        testing_aspect = _TESTING_ASPECT,
    )

def split_source_mode_test(name, target, sources = ["a.dart", "meta.dart"]):
    """Tests that a target is analyzed from its closure's sources, with the split flag on.

    Args:
      name: Name of the test.
      target: The `dart_library` to analyze.
      sources: Basenames of files of its closure its analysis must stage.
    """
    analysis_test(
        name = name,
        impl = _source_mode_test_impl,
        attr_values = {
            "size": "small",
            "sources": sources,
        },
        attrs = {"sources": attr.string_list()},
        config_settings = {
            SPLIT_FLAG: True,
            SUMMARIES_FLAG: True,
        },
        target = target,
        testing_aspect = _TESTING_ASPECT,
    )
