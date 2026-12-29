"""The one place that decides Flutter's build mode: debug, profile or release.

- A rule carries `BUILD_MODE_ATTR` and asks `flutter_build_mode(ctx)` (`common.bzl`), or `is_debug_build(ctx)`.
- A `select()` names `:dbg`, `:android_dbg` or `:profile`, which ask the target `:flutter_mode` or agree with it.
- A transition calls `build_mode` with the settings it reads.

Nothing else reads the compilation mode without its reason beside it: `bazel run //inventory:lint` in
`rules_dart/tools` finds it (`flutter-build-mode`).

An attribute can still decide in place of the build: `variant` of an Android app (`android_model/rules.bzl`) and
`profile` of an integration test (`flutter_integration_test_common.bzl`) and of a web test. `//flutter:release` is
`-c opt` alone, so with a plain build that is a release (`fastbuild_mode`) the iOS pods and the development
`Info.plist` are those of a debug build.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")

visibility(["//flutter/..."])

# What a plain build is while `//flutter:fastbuild_mode` says nothing.
_DEFAULT_FASTBUILD_MODE = "debug"

def build_mode(compilation_mode, profile = False, fastbuild_mode = ""):
    """Flutter's build mode for a configuration.

    Args:
        compilation_mode: Bazel's `-c`: `"fastbuild"`, `"dbg"` or `"opt"`.
        profile: The value of `//flutter:profile`, which counts only with `"opt"`.
        fastbuild_mode: The value of `//flutter:fastbuild_mode`, which counts only with `"fastbuild"`.

    Returns:
        `"debug"`, `"profile"` or `"release"`.
    """
    if compilation_mode == "dbg":
        return "debug"
    if compilation_mode == "fastbuild":
        return fastbuild_mode or _DEFAULT_FASTBUILD_MODE
    return "profile" if profile else "release"

# lint-allow: flutter-build-mode written for a debug build, and given back by `replaced_by_debug_build`
_COMPILATION_MODE = "//command_line_option:compilation_mode"
_PROFILE = str(Label("//flutter:profile"))
_IOS_MULTI_CPUS = "//command_line_option:ios_multi_cpus"
_BEFORE_DEBUG = str(Label("//flutter/private/settings:options_before_debug"))

# What a transition to a debug build reads and may write.
DEBUG_BUILD_OPTIONS = [_COMPILATION_MODE, _PROFILE, _IOS_MULTI_CPUS, _BEFORE_DEBUG]
NO_DEBUG_BUILD = {_BEFORE_DEBUG: []}

def debug_build_settings(settings, ios_multi_cpus = None):
    """A debug build below a rule of ours, whatever the command line says, with a note of the options it replaces.

    The debug modules of an application follow the command line and not the rule, so that they are the modules of
    the tests: `replaced_by_debug_build` reads the note on their edge. Without a change there is none.

    Args:
        settings: A transition's settings, with `DEBUG_BUILD_OPTIONS`.
        ios_multi_cpus: The `--ios_multi_cpus` of the debug build; None leaves it.

    Returns:
        A dict with a value for each of `DEBUG_BUILD_OPTIONS`.
    """
    mode = str(settings[_COMPILATION_MODE])  # Not a string in a transition.
    before = [mode, str(settings[_PROFILE])] + list(settings[_IOS_MULTI_CPUS])
    cpus = list(settings[_IOS_MULTI_CPUS]) if ios_multi_cpus == None else ios_multi_cpus
    if settings[_BEFORE_DEBUG] and mode == "dbg":
        before = settings[_BEFORE_DEBUG]
    elif before == ["dbg", "False"] + cpus:
        before = []
    return {_COMPILATION_MODE: "dbg", _PROFILE: False, _IOS_MULTI_CPUS: cpus, _BEFORE_DEBUG: before}

def replaced_by_debug_build(settings):
    """The options as they were above `debug_build_settings`; unchanged where a rule of the user set another mode since.

    Args:
        settings: A transition's settings, with `DEBUG_BUILD_OPTIONS`.

    Returns:
        A dict with a value for each of `DEBUG_BUILD_OPTIONS`.
    """
    before = settings[_BEFORE_DEBUG]
    if not before or str(settings[_COMPILATION_MODE]) != "dbg":
        return {o: settings[o] for o in DEBUG_BUILD_OPTIONS} | NO_DEBUG_BUILD
    return {_COMPILATION_MODE: before[0], _PROFILE: before[1] == "True", _IOS_MULTI_CPUS: before[2:]} | NO_DEBUG_BUILD

BuildModeInfo = provider(
    doc = "Flutter's build mode in the configuration of the target that provides it.",
    fields = {
        "bazel_mode": "str: Bazel's `-c`, for messages.",
        "debug_by_default": "bool: whether this is a debug build with neither `-c` nor `//flutter:fastbuild_mode` named.",
        "mode": "str: `\"debug\"`, `\"profile\"` or `\"release\"`.",
        "plain_debug": "bool: whether this is a debug build without `-c`.",
        "profile_without_opt": "bool: whether `//flutter:profile` is set without `-c opt`, which an application refuses.",
    },
)

def _flutter_build_mode_impl(ctx):
    profile = ctx.attr._profile_flag[BuildSettingInfo].value

    # lint-allow: flutter-build-mode the one reader for rules and for `select()`
    compilation_mode = ctx.var["COMPILATION_MODE"]
    fastbuild_mode = ctx.attr._fastbuild_mode[BuildSettingInfo].value
    mode = build_mode(compilation_mode, profile, fastbuild_mode)
    plain_debug = compilation_mode == "fastbuild" and mode == "debug"
    return [
        BuildModeInfo(
            bazel_mode = compilation_mode,
            debug_by_default = plain_debug and not fastbuild_mode,
            mode = mode,
            plain_debug = plain_debug,
            profile_without_opt = profile and compilation_mode != "opt",
        ),
        config_common.FeatureFlagInfo(value = mode),
    ]

# rule_test_coverage: no-actions
flutter_build_mode_flag = rule(
    implementation = _flutter_build_mode_impl,
    doc = "Provides `BuildModeInfo`, and the mode as a value for `config_setting.flag_values`.",
    attrs = {
        "_fastbuild_mode": attr.label(
            doc = "The //flutter:fastbuild_mode build setting.",
            default = Label("//flutter:fastbuild_mode"),
            providers = [BuildSettingInfo],
        ),
        "_profile_flag": attr.label(
            doc = "The //flutter:profile build setting.",
            default = Label("//flutter:profile"),
            providers = [BuildSettingInfo],
        ),
    },
)

BUILD_MODE_ATTR = {
    "_build_mode": attr.label(
        doc = "Flutter's build mode. Read through `flutter_build_mode` or `is_debug_build`.",
        default = Label("//flutter/private:flutter_mode"),
        providers = [BuildModeInfo],
    ),
}

def is_debug_build(ctx):
    """Whether the build is Flutter's debug mode, also with a `//flutter:profile` that an application refuses.

    Args:
        ctx: Rule or aspect context. One without `BUILD_MODE_ATTR` (a rule of a user's over
            `flutter_kernel_compile_action`) cannot see `//flutter:fastbuild_mode`: only `-c dbg` is debug there,
            whatever the setting says.

    Returns:
        A bool.
    """
    target = getattr(getattr(ctx, "attr", None), "_build_mode", None)
    if target != None:
        return target[BuildModeInfo].mode == "debug"

    # lint-allow: flutter-build-mode a user's rule without the attribute
    return ctx.var["COMPILATION_MODE"] == "dbg"
