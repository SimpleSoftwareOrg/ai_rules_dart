"""`build_mode.bzl`: rules and `select()` get the same build mode in every configuration."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR", "BuildModeInfo", "build_mode", "is_debug_build")

visibility(["//flutter/tests/..."])

# (Bazel's -c, //flutter:profile, //flutter:fastbuild_mode): Flutter's mode. An application refuses the profile flag
# without `-c opt`. The setting decides for a build without `-c` and for no other.
_MODES = {
    ("dbg", False, ""): "debug",
    ("dbg", False, "debug"): "debug",
    ("dbg", False, "release"): "debug",
    ("dbg", True, ""): "debug",
    ("fastbuild", False, ""): "release",
    ("fastbuild", False, "debug"): "debug",
    ("fastbuild", False, "release"): "release",
    ("fastbuild", True, ""): "release",
    ("fastbuild", True, "debug"): "debug",
    ("opt", False, ""): "release",
    ("opt", False, "debug"): "release",
    ("opt", True, ""): "profile",
    ("opt", True, "debug"): "profile",
}

_SeenInfo = provider(
    doc = "What a rule sees of the build mode.",
    fields = {
        "info": "The `BuildModeInfo`.",
        "is_debug": "The answer of `is_debug_build`.",
        "selected": "The arm that a `select()` took.",
    },
)

def _reader_impl(ctx):
    return [_SeenInfo(
        info = ctx.attr._build_mode[BuildModeInfo],
        is_debug = is_debug_build(ctx),
        selected = ctx.attr.selected,
    )]

_reader = rule(
    implementation = _reader_impl,
    attrs = {"selected": attr.string()} | BUILD_MODE_ATTR,
)

def _function_test_impl(ctx):
    env = unittest.begin(ctx)
    for (compilation_mode, profile, fastbuild_mode), mode in _MODES.items():
        asserts.equals(
            env,
            mode,
            build_mode(compilation_mode, profile, fastbuild_mode),
            "-c %s, profile %s, fastbuild_mode %r" % (compilation_mode, profile, fastbuild_mode),
        )
    return unittest.end(env)

_function_test = unittest.make(_function_test_impl)

def _agree_test_impl(ctx):
    env = analysistest.begin(ctx)
    seen = analysistest.target_under_test(env)[_SeenInfo]
    asserts.equals(env, ctx.attr.mode, seen.info.mode)
    asserts.equals(env, ctx.attr.mode == "debug", seen.is_debug)
    asserts.equals(env, ctx.attr.mode, seen.selected)
    asserts.equals(env, ctx.attr.refused, seen.info.profile_without_opt)
    return analysistest.end(env)

def _make(compilation_mode, profile = False, fastbuild_mode = ""):
    return analysistest.make(
        _agree_test_impl,
        attrs = {"mode": attr.string(), "refused": attr.bool()},
        config_settings = {
            "//command_line_option:compilation_mode": compilation_mode,
            str(Label("//flutter:profile")): profile,
            str(Label("//flutter:fastbuild_mode")): fastbuild_mode,
        },
    )

_dbg_test = _make("dbg")
_dbg_set_debug_test = _make("dbg", fastbuild_mode = "debug")
_dbg_set_release_test = _make("dbg", fastbuild_mode = "release")
_dbg_profile_test = _make("dbg", profile = True)
_fastbuild_test = _make("fastbuild")
_fastbuild_set_debug_test = _make("fastbuild", fastbuild_mode = "debug")
_fastbuild_set_release_test = _make("fastbuild", fastbuild_mode = "release")
_fastbuild_profile_test = _make("fastbuild", profile = True)
_fastbuild_profile_set_debug_test = _make("fastbuild", profile = True, fastbuild_mode = "debug")
_opt_test = _make("opt")
_opt_set_debug_test = _make("opt", fastbuild_mode = "debug")
_opt_profile_test = _make("opt", profile = True)
_opt_profile_set_debug_test = _make("opt", profile = True, fastbuild_mode = "debug")

_TESTS = {
    ("dbg", False, ""): _dbg_test,
    ("dbg", False, "debug"): _dbg_set_debug_test,
    ("dbg", False, "release"): _dbg_set_release_test,
    ("dbg", True, ""): _dbg_profile_test,
    ("fastbuild", False, ""): _fastbuild_test,
    ("fastbuild", False, "debug"): _fastbuild_set_debug_test,
    ("fastbuild", False, "release"): _fastbuild_set_release_test,
    ("fastbuild", True, ""): _fastbuild_profile_test,
    ("fastbuild", True, "debug"): _fastbuild_profile_set_debug_test,
    ("opt", False, ""): _opt_test,
    ("opt", False, "debug"): _opt_set_debug_test,
    ("opt", True, ""): _opt_profile_test,
    ("opt", True, "debug"): _opt_profile_set_debug_test,
}

def build_mode_test_suite(name):
    """The function alone, then a rule and a `select()` in each configuration.

    Args:
      name: The test_suite name.
    """
    _reader(
        name = "_build_mode_reader",
        selected = select({
            "//flutter:debug": "debug",
            "//flutter/private:profile": "profile",
            "//conditions:default": "release",
        }),
        tags = ["manual"],
    )
    _function_test(name = name + "_function_test")
    tests = [":" + name + "_function_test"]
    for (compilation_mode, profile, fastbuild_mode), rule in _TESTS.items():
        test_name = "_".join([name, compilation_mode] + (["profile"] if profile else []) + (["set", fastbuild_mode] if fastbuild_mode else []) + ["test"])
        rule(
            name = test_name,
            target_under_test = ":_build_mode_reader",
            mode = _MODES[(compilation_mode, profile, fastbuild_mode)],
            refused = profile and compilation_mode != "opt",
        )
        tests.append(":" + test_name)
    native.test_suite(name = name, tests = tests)
