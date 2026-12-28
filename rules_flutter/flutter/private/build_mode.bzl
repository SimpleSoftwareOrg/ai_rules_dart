"""The one place that decides Flutter's build mode: debug, profile or release.

- A rule carries `BUILD_MODE_ATTR` and asks `flutter_build_mode(ctx)` (`common.bzl`), or `is_debug_build(ctx)`.
- A `select()` names `:dbg`, `:android_dbg` or `:profile`, which ask the target `:flutter_mode` or agree with it.
- A transition calls `build_mode` with the settings it reads.

Nothing else reads the compilation mode without its reason beside it: `bazel run //inventory:lint` in
`rules_dart/tools` finds it (`flutter-build-mode`).
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")

visibility(["//flutter/..."])

def build_mode(compilation_mode, profile = False):
    """Flutter's build mode for a configuration.

    Args:
        compilation_mode: Bazel's `-c`: `"fastbuild"`, `"dbg"` or `"opt"`.
        profile: The value of `//flutter:profile`, which counts only with `"opt"`.

    Returns:
        `"debug"`, `"profile"` or `"release"`.
    """
    if compilation_mode == "dbg":
        return "debug"
    return "profile" if profile and compilation_mode == "opt" else "release"

BuildModeInfo = provider(
    doc = "Flutter's build mode in the configuration of the target that provides it.",
    fields = {
        "bazel_mode": "str: Bazel's `-c`, for messages.",
        "mode": "str: `\"debug\"`, `\"profile\"` or `\"release\"`.",
        "profile_without_opt": "bool: whether `//flutter:profile` is set without `-c opt`, which an application refuses.",
    },
)

def _flutter_build_mode_impl(ctx):
    profile = ctx.attr._profile_flag[BuildSettingInfo].value

    # lint-allow: flutter-build-mode the one reader for rules and for `select()`
    compilation_mode = ctx.var["COMPILATION_MODE"]
    mode = build_mode(compilation_mode, profile)
    return [
        BuildModeInfo(
            bazel_mode = compilation_mode,
            mode = mode,
            profile_without_opt = profile and compilation_mode != "opt",
        ),
        config_common.FeatureFlagInfo(value = mode),
    ]

# rule_test_coverage: no-actions
flutter_build_mode_flag = rule(
    implementation = _flutter_build_mode_impl,
    doc = "Provides `BuildModeInfo`, and the mode as a value for `config_setting.flag_values`.",
    attrs = {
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
            `flutter_kernel_compile_action`) knows Bazel's `-c` alone.

    Returns:
        A bool.
    """
    target = getattr(ctx.attr, "_build_mode", None)
    if target != None:
        return target[BuildModeInfo].mode == "debug"

    # lint-allow: flutter-build-mode a user's rule without the attribute
    return build_mode(ctx.var["COMPILATION_MODE"]) == "debug"
