"""Tests that `project_layout` stages only governing `analysis_options.yaml` files.

Pins the behavior of issue #847:
1. A target with a nested `analysis_options.yaml` stages only the listed
   options files at or above its own sources (`DartAnalyze` in summary and
   source modes, `DartFormat`, and `DartFix`).
2. Sibling packages' options files and options files deeper than the target's
   sources are excluded from both action inputs and `.layout` manifest
   `options` records.
3. Action inputs and `.layout` manifests are invariant to adding or changing
   an unrelated sibling package's options file in `dart_analysis_config`.
4. Sibling relative `include:` (`include: ../pkg_b/analysis_options.yaml`) does
   not stage the sibling's options file.
"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:util.bzl", "util")
load("//dart/private:dart_analyze_aspect.bzl", "dart_analyze")
load("//dart/private:dart_analyzer_summary.bzl", "dart_analyzer_summary")
load(":summaries_flag_test_lib.bzl", "SUMMARIES_FLAG")

visibility(["//dart/..."])

_TESTING_ASPECT = util.make_testing_aspect([dart_analyze, dart_analyzer_summary])

_CONFIG_FLAG = str(Label("//dart:analysis_config"))

_FIXTURE_ROOT = "dart/tests/options_staging_fixture"

_InspectActionsInfo = provider(
    doc = "Actions collected from a target under `dart_analyze`.",
    fields = ["actions"],
)

def _inspect_actions_aspect_impl(target, _ctx):
    return [_InspectActionsInfo(actions = target.actions)]

_inspect_actions_aspect = aspect(
    implementation = _inspect_actions_aspect_impl,
    requires = [dart_analyze, dart_analyzer_summary],
)

def _config_transition_impl(attr_name):
    def _impl(settings, attr):
        _ = settings
        return {
            "//dart:analysis_config": getattr(attr, attr_name),
            "//dart:analyzer_summaries": attr.summaries,
        }

    return transition(
        implementation = _impl,
        inputs = [],
        outputs = ["//dart:analysis_config", "//dart:analyzer_summaries"],
    )

_left_transition = _config_transition_impl("left_config")
_right_transition = _config_transition_impl("right_config")

_PairActionsInfo = provider(
    doc = "Actions of the same target evaluated under two `analysis_config` settings.",
    fields = ["left_actions", "right_actions"],
)

def _pair_probe_impl(ctx):
    return [
        DefaultInfo(),
        _PairActionsInfo(
            left_actions = ctx.attr.left_target[0][_InspectActionsInfo].actions,
            right_actions = ctx.attr.right_target[0][_InspectActionsInfo].actions,
        ),
    ]

_pair_probe = rule(
    implementation = _pair_probe_impl,
    attrs = {
        "left_config": attr.label(mandatory = True),
        "right_config": attr.label(mandatory = True),
        "summaries": attr.bool(mandatory = True),
        "left_target": attr.label(
            mandatory = True,
            cfg = _left_transition,
            aspects = [_inspect_actions_aspect],
        ),
        "right_target": attr.label(
            mandatory = True,
            cfg = _right_transition,
            aspects = [_inspect_actions_aspect],
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)

def _action_by_mnemonic(env, actions, mnemonic):
    matches = [a for a in actions if a.mnemonic == mnemonic]
    env.expect.that_collection([a.mnemonic for a in matches]).contains_exactly([mnemonic])
    return matches[0] if matches else None

def _options_inputs(action):
    return sorted([
        f.short_path
        for f in action.inputs.to_list()
        if f.basename == "analysis_options.yaml"
    ])

def _layout_writer(env, actions, action):
    layouts = [f for f in action.inputs.to_list() if f.basename.endswith(".layout")]
    env.expect.that_int(len(layouts)).equals(1)
    if not layouts:
        return None
    layout_file = layouts[0]
    writers = [a for a in actions if layout_file in a.outputs.to_list()]
    env.expect.that_int(len(writers)).equals(1)
    return writers[0] if writers else None

def _layout_lines(writer):
    if writer.content != None:
        return writer.content.split("\n")
    return writer.argv or []

def _layout_options_records(writer):
    return sorted([
        line.split("\t")[2]
        for line in _layout_lines(writer)
        if line.startswith("options\t")
    ])

def _staged_options_test_impl(env, target):
    """Asserts only governing options files enter action inputs and `.layout` manifests."""
    expected = sorted(env.ctx.attr.expected_options)
    actions = target.actions
    for mnemonic in ["DartAnalyze", "DartFormat", "DartFix"]:
        action = _action_by_mnemonic(env, actions, mnemonic)
        if action == None:
            continue
        env.expect.that_collection(_options_inputs(action)).contains_exactly(expected)
        writer = _layout_writer(env, actions, action)
        if writer != None:
            env.expect.that_collection(_layout_options_records(writer)).contains_exactly(expected)

def _sibling_invariance_test_impl(env, target):
    """Asserts `DartAnalyze`, `DartFormat`, and `DartFix` inputs are invariant to sibling options."""
    pair = target[_PairActionsInfo]
    for mnemonic in ["DartAnalyze", "DartFormat", "DartFix"]:
        left = _action_by_mnemonic(env, pair.left_actions, mnemonic)
        right = _action_by_mnemonic(env, pair.right_actions, mnemonic)
        if left == None or right == None:
            continue
        left_paths = sorted([f.short_path for f in left.inputs.to_list()])
        right_paths = sorted([f.short_path for f in right.inputs.to_list()])
        env.expect.that_collection(left_paths).contains_exactly(right_paths).in_order()
        left_writer = _layout_writer(env, pair.left_actions, left)
        right_writer = _layout_writer(env, pair.right_actions, right)
        if left_writer != None and right_writer != None:
            left_lines = [
                line
                for line in _layout_lines(left_writer)
                if not line.startswith("origin\tthe analysis config ")
            ]
            right_lines = [
                line
                for line in _layout_lines(right_writer)
                if not line.startswith("origin\tthe analysis config ")
            ]
            env.expect.that_collection(left_lines).contains_exactly(
                right_lines,
            ).in_order()

def options_staging_test_suite(name):
    """Declares tests pinning governing-only `analysis_options.yaml` staging.

    Args:
      name: Name prefix for the generated test targets.
    """
    expected_pkg_a = [
        _FIXTURE_ROOT + "/analysis_options.yaml",
        _FIXTURE_ROOT + "/pkg_a/analysis_options.yaml",
    ]
    for mode_suffix, summaries in [("summary", True), ("source", False)]:
        analysis_test(
            name = "%s_pkg_a_%s_test" % (name, mode_suffix),
            attr_values = {
                "size": "small",
                "expected_options": expected_pkg_a,
            },
            attrs = {"expected_options": attr.string_list(mandatory = True)},
            config_settings = {
                _CONFIG_FLAG: Label("//" + _FIXTURE_ROOT + ":config_with_sibling"),
                SUMMARIES_FLAG: summaries,
            },
            impl = _staged_options_test_impl,
            target = "//" + _FIXTURE_ROOT + "/pkg_a",
            testing_aspect = _TESTING_ASPECT,
        )

        util.helper_target(
            _pair_probe,
            name = "%s_invariance_%s_probe" % (name, mode_suffix),
            left_config = "//" + _FIXTURE_ROOT + ":config_with_sibling",
            left_target = "//" + _FIXTURE_ROOT + "/pkg_a",
            right_config = "//" + _FIXTURE_ROOT + ":config_without_sibling",
            right_target = "//" + _FIXTURE_ROOT + "/pkg_a",
            summaries = summaries,
        )
        analysis_test(
            name = "%s_sibling_invariance_%s_test" % (name, mode_suffix),
            attr_values = {"size": "small"},
            impl = _sibling_invariance_test_impl,
            target = ":%s_invariance_%s_probe" % (name, mode_suffix),
        )

    # A deeper file in `pkg_a/lib/sub/` receives root, `pkg_a`, and `pkg_a/lib/sub`
    # options, and still excludes sibling `pkg_b`.
    analysis_test(
        name = name + "_pkg_a_sub_test",
        attr_values = {
            "size": "small",
            "expected_options": expected_pkg_a + [
                _FIXTURE_ROOT + "/pkg_a/lib/sub/analysis_options.yaml",
            ],
        },
        attrs = {"expected_options": attr.string_list(mandatory = True)},
        config_settings = {
            _CONFIG_FLAG: Label("//" + _FIXTURE_ROOT + ":config_with_sibling"),
            SUMMARIES_FLAG: True,
        },
        impl = _staged_options_test_impl,
        target = "//" + _FIXTURE_ROOT + "/pkg_a:pkg_a_sub",
        testing_aspect = _TESTING_ASPECT,
    )

    # A sibling relative `include:` does not stage `pkg_b/analysis_options.yaml`.
    analysis_test(
        name = name + "_sibling_include_excluded_test",
        attr_values = {
            "size": "small",
            "expected_options": [
                _FIXTURE_ROOT + "/analysis_options.yaml",
                _FIXTURE_ROOT + "/pkg_sibling_inc/analysis_options.yaml",
            ],
        },
        attrs = {"expected_options": attr.string_list(mandatory = True)},
        config_settings = {
            _CONFIG_FLAG: Label("//" + _FIXTURE_ROOT + ":config_sibling_include"),
            SUMMARIES_FLAG: True,
        },
        impl = _staged_options_test_impl,
        target = "//" + _FIXTURE_ROOT + "/pkg_sibling_inc",
        testing_aspect = _TESTING_ASPECT,
    )
