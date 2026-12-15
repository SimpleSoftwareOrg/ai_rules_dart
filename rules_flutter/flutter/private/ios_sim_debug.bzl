"""Transition an iOS app dependency to a debug, simulator build.

Flutter runs the JIT (debug) engine on the iOS simulator — the release/AOT
engine is device-only — so a runtime simulator test must build the app with
`-c dbg --ios_multi_cpus=sim_arm64`. Applying that via a transition on just
the app keeps the surrounding test runner in the default configuration.

A debug build is never a profile build, so the transition also clears the
`//flutter:profile` build setting. That lets `bazel test --config=profile`
analyse this app in debug mode instead of failing in `flutter_build_mode`,
which rejects profile mode outside `-c opt`.
"""

load(":flutter_drive_test.bzl", _flutter_drive_test = "flutter_drive_test")

visibility(["//flutter/..."])

_PROFILE_FLAG = str(Label("//flutter:profile"))
_TREE_OUTPUTS_FLAG = str(Label("@rules_apple//apple/build_settings:use_tree_artifacts_outputs"))

# The iOS-simulator leg of `flutter_drive_test` lives with the other simulator
# rules so that `ios.bzl` exports it from one place.
flutter_drive_test = _flutter_drive_test

def ios_sim_debug_transition_impl(settings, attr):
    """Transition implementation that selects a debug simulator build.

    Args:
      settings: The incoming build settings: whether rules_apple writes app directories.
      attr: The attributes of the transitioned rule: `app_directory` asks for a directory.

    Returns:
      A dict setting `-c dbg`, `--ios_multi_cpus=sim_arm64`, clearing `//flutter:profile` and
      choosing between an `.ipa` and an `.app` directory.
    """
    return {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:ios_multi_cpus": ["sim_arm64"],
        _PROFILE_FLAG: False,
        _TREE_OUTPUTS_FLAG: attr.app_directory or settings[_TREE_OUTPUTS_FLAG],
    }

_ios_sim_debug_transition = transition(
    implementation = ios_sim_debug_transition_impl,
    inputs = [_TREE_OUTPUTS_FLAG],
    outputs = [
        "//command_line_option:compilation_mode",
        "//command_line_option:ios_multi_cpus",
        _PROFILE_FLAG,
        _TREE_OUTPUTS_FLAG,
    ],
)

def _ios_sim_debug_app_impl(ctx):
    # A 1:1 transition makes `app` a single-element list.
    return [DefaultInfo(files = ctx.attr.app[0][DefaultInfo].files)]

# rule_test_coverage: no-actions
ios_sim_debug_app = rule(
    implementation = _ios_sim_debug_app_impl,
    attrs = {
        "app": attr.label(
            cfg = _ios_sim_debug_transition,
            mandatory = True,
            doc = "The ios_application to rebuild for the simulator in debug.",
        ),
        "app_directory": attr.bool(
            doc = "Whether the app comes as an `.app` directory instead of an `.ipa`. `simctl install` takes the directory, so nothing is packed and unpacked.",
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
            doc = "Allowlist for the function transition on `app`.",
        ),
    },
    doc = "Re-exposes an iOS app built for the simulator in debug (JIT) mode, with the profile build setting cleared.",
)
