"""`build_mode.bzl`: rules and `select()` get the same build mode in every configuration."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR", "BuildModeInfo", "build_mode", "is_debug_build")

visibility(["//flutter/tests/..."])

# (Bazel's -c, //flutter:profile): Flutter's mode. An application refuses the flag without `-c opt`.
_MODES = {
    ("dbg", False): "debug",
    ("dbg", True): "debug",
    ("fastbuild", False): "release",
    ("fastbuild", True): "release",
    ("opt", False): "release",
    ("opt", True): "profile",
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
    for (compilation_mode, profile), mode in _MODES.items():
        asserts.equals(env, mode, build_mode(compilation_mode, profile), "-c %s, profile %s" % (compilation_mode, profile))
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

def _make(compilation_mode, profile):
    return analysistest.make(
        _agree_test_impl,
        attrs = {"mode": attr.string(), "refused": attr.bool()},
        config_settings = {
            "//command_line_option:compilation_mode": compilation_mode,
            str(Label("//flutter:profile")): profile,
        },
    )

_dbg_test = _make("dbg", False)
_dbg_profile_test = _make("dbg", True)
_fastbuild_test = _make("fastbuild", False)
_fastbuild_profile_test = _make("fastbuild", True)
_opt_test = _make("opt", False)
_opt_profile_test = _make("opt", True)

def build_mode_test_suite(name):
    """The function alone, then a rule and a `select()` in each configuration.

    Args:
      name: The test_suite name.
    """
    _reader(
        name = "_build_mode_reader",
        selected = select({
            "//flutter/private:dbg": "debug",
            "//flutter/private:profile": "profile",
            "//conditions:default": "release",
        }),
        tags = ["manual"],
    )
    _function_test(name = name + "_function_test")
    tests = [":" + name + "_function_test"]
    for (compilation_mode, profile), rule in {
        ("dbg", False): _dbg_test,
        ("dbg", True): _dbg_profile_test,
        ("fastbuild", False): _fastbuild_test,
        ("fastbuild", True): _fastbuild_profile_test,
        ("opt", False): _opt_test,
        ("opt", True): _opt_profile_test,
    }.items():
        test_name = "%s_%s%s_test" % (name, compilation_mode, "_profile" if profile else "")
        rule(
            name = test_name,
            target_under_test = ":_build_mode_reader",
            mode = _MODES[(compilation_mode, profile)],
            refused = profile and compilation_mode != "opt",
        )
        tests.append(":" + test_name)
    native.test_suite(name = name, tests = tests)
