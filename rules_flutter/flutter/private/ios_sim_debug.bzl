"""Transition an iOS app dependency to a debug build, for the simulator or for an iPhone.

Flutter runs the JIT (debug) engine on the iOS simulator — the release/AOT
engine is device-only — so a runtime simulator test must build the app with
`-c dbg --ios_multi_cpus=sim_arm64`. Applying that via a transition on just
the app keeps the surrounding test runner in the default configuration.

A debug build is never a profile build, so the transition also clears the
`//flutter:profile` build setting. That lets `bazel test --config=profile`
analyse this app in debug mode instead of failing in `flutter_build_mode`,
which rejects profile mode outside `-c opt`.
"""

load("//flutter/private:build_mode.bzl", "IOS_MULTI_CPUS", "IOS_MULTI_CPUS_REPLACED", "set_ios_multi_cpus")
load("//flutter/private:debug_guard.bzl", "DEBUG_IOS_APP_SUFFIX", "IosDeviceDebugAppInfo")
load("//flutter/private:desktop_beta.bzl", "shown_label")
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
    } | set_ios_multi_cpus(settings, "sim_arm64")

def ios_device_debug_transition_impl(settings, _attr):
    """`ios_sim_debug_transition_impl` for an iPhone or iPad.

    Args:
      settings: The incoming `--ios_multi_cpus`, and whether a rule above replaced it.
      _attr: The attributes of the transitioned rule; unused.

    Returns:
      The same settings, with `--ios_multi_cpus=arm64`.
    """
    return ios_sim_debug_transition_impl(settings, _attr) | set_ios_multi_cpus(settings, "arm64")

_DEBUG_APP_SETTINGS = dict(
    inputs = [IOS_MULTI_CPUS, IOS_MULTI_CPUS_REPLACED],
    outputs = [
        "//command_line_option:compilation_mode",
        IOS_MULTI_CPUS,
        IOS_MULTI_CPUS_REPLACED,
        _PROFILE_FLAG,
    ],
)

ios_sim_debug_transition = transition(implementation = ios_sim_debug_transition_impl, **_DEBUG_APP_SETTINGS)

ios_device_debug_transition = transition(implementation = ios_device_debug_transition_impl, **_DEBUG_APP_SETTINGS)

_IosSimulatorDebugAppInfo = provider(
    doc = "Says that a target is a `flutter_ios_simulator_debug_app`: a simulator app, whatever is around it.",
    fields = {},
)

def _flutter_ios_simulator_debug_app_impl(ctx):
    # A 1:1 transition makes `app` a single-element list.
    return [
        DefaultInfo(files = ctx.attr.app[0][DefaultInfo].files),
        _IosSimulatorDebugAppInfo(),
    ]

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

def _ios_device_debug_app_impl(ctx):
    app = ctx.attr.app[0]
    if _IosSimulatorDebugAppInfo in app:
        fail("%s: `app` %s is an app for the simulator. Name the `flutter_ios_app` or `ios_application` that it builds." % (
            shown_label(ctx.label),
            shown_label(app.label),
        ))
    found = [f for f in ctx.files.app if f.extension in ("ipa", "app")]
    if len(found) != 1:
        fail("%s: `app` %s must build one .ipa or .app, and builds %s" % (
            shown_label(ctx.label),
            shown_label(app.label),
            [f.basename for f in ctx.files.app],
        ))
    out = found[0]
    if out.extension == "ipa":
        # Apple's upload tools take an .ipa and no .zip.
        out = ctx.actions.declare_file(ctx.label.name + DEBUG_IOS_APP_SUFFIX)
        ctx.actions.symlink(output = out, target_file = found[0])
    return [
        DefaultInfo(files = depset([out])),
        IosDeviceDebugAppInfo(app = app.label, target = ctx.label),
    ]

_ios_device_debug_app = rule(
    implementation = _ios_device_debug_app_impl,
    attrs = _IOS_SIM_DEBUG_ATTRS | {
        "app": attr.label(
            cfg = ios_device_debug_transition,
            mandatory = True,
            doc = "The ios_application to rebuild for an iPhone or iPad in debug.",
        ),
    },
    doc = "The rule behind `flutter_ios_device_debug_app`.",
)

def flutter_ios_device_debug_app(name, app, **kwargs):
    """Experimental. An iOS app built for an iPhone or iPad in debug (JIT) mode, for `flutter_dev`.

    It sets `-c dbg` and `--ios_multi_cpus=arm64` for the app alone. The command line names neither, so Bazel keeps its
    analysis when tests and the app on a phone are built in turn.

    The output is no `.ipa` but `<name>.debug_ios_app.zip`, and what ships an app refuses this target: a debug app
    starts only from a tool. Its name and its output may change in a minor release.

    Args:
        name: Name of the target.
        app: The `flutter_ios_app` or `ios_application` to build, with its `provisioning_profile`.
        **kwargs: Common attributes. `tags` defaults to `["manual"]`, as in `flutter_ios_app`: `bazel build //...` must
            not need a provisioning profile.
    """
    _ios_device_debug_app(
        name = name,
        app = app,
        tags = kwargs.pop("tags", ["manual"]),
        **kwargs
    )
