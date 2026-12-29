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

load("//flutter/private:build_mode.bzl", "IOS_MULTI_CPUS", "IOS_MULTI_CPUS_REPLACED", "simulator_ios_multi_cpus")
load(":flutter_drive_test.bzl", _flutter_drive_test = "flutter_drive_test")

visibility(["//flutter/..."])

_PROFILE_FLAG = str(Label("//flutter:profile"))

# The iOS-simulator leg of `flutter_drive_test` lives with the other simulator
# rules so that `ios.bzl` exports it from one place.
flutter_drive_test = _flutter_drive_test

def ios_sim_debug_transition_impl(settings, _attr):
    """Transition implementation that selects a debug simulator build.

    Args:
      settings: The incoming `--ios_multi_cpus`, and whether a rule above replaced it.
      _attr: The attributes of the transitioned rule; unused.

    Returns:
      A dict setting `-c dbg`, `--ios_multi_cpus=sim_arm64` and clearing `//flutter:profile`, and whether
      `--ios_multi_cpus` was another one, for the app's debug modules.
    """
    return {
        "//command_line_option:compilation_mode": "dbg",
        _PROFILE_FLAG: False,
    } | simulator_ios_multi_cpus(settings)

ios_sim_debug_transition = transition(
    implementation = ios_sim_debug_transition_impl,
    inputs = [IOS_MULTI_CPUS, IOS_MULTI_CPUS_REPLACED],
    outputs = [
        "//command_line_option:compilation_mode",
        IOS_MULTI_CPUS,
        IOS_MULTI_CPUS_REPLACED,
        _PROFILE_FLAG,
    ],
)

def _flutter_ios_simulator_debug_app_impl(ctx):
    # A 1:1 transition makes `app` a single-element list.
    return [DefaultInfo(files = ctx.attr.app[0][DefaultInfo].files)]

def _legacy_ios_sim_debug_app_impl(ctx):
    # buildifier: disable=print
    print(
        "%s: `ios_sim_debug_app` is deprecated and will be removed in 2.0.0; " % ctx.label +
        "use `flutter_ios_simulator_debug_app` instead: " +
        "buildozer 'set kind flutter_ios_simulator_debug_app' //...:%ios_sim_debug_app " +
        "(and update load(\"@rules_flutter//flutter:ios.bzl\", ...) to `flutter_ios_simulator_debug_app`)",
    )
    return _flutter_ios_simulator_debug_app_impl(ctx)

_IOS_SIM_DEBUG_ATTRS = {
    "app": attr.label(
        cfg = ios_sim_debug_transition,
        mandatory = True,
        doc = "The ios_application to rebuild for the simulator in debug.",
    ),
    "_allowlist_function_transition": attr.label(
        default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        doc = "Allowlist for the function transition on `app`.",
    ),
}

# rule_test_coverage: no-actions
flutter_ios_simulator_debug_app = rule(
    implementation = _flutter_ios_simulator_debug_app_impl,
    attrs = _IOS_SIM_DEBUG_ATTRS,
    doc = "Re-exposes an iOS app built for the simulator in debug (JIT) mode, with the profile build setting cleared.",
)

# rule_test_coverage: no-actions
ios_sim_debug_app = rule(
    implementation = _legacy_ios_sim_debug_app_impl,
    attrs = _IOS_SIM_DEBUG_ATTRS,
    doc = "Deprecated. Use `flutter_ios_simulator_debug_app` instead; removed in 2.0.0.",
)
