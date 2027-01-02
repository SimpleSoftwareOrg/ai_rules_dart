"""Analysis tests of `//flutter/private:reload_compiler`, which `flutter_dev` builds.

The toolchain here has a compiler only with `@rules_dart//dart:reload_compiler` on, as the one of a
Dart SDK. So the target has one only if it turned the flag on itself, and nothing else may see it.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")

visibility(["//flutter/tests/..."])

_DART_VERSION = "9.8.7"

def _sdk_impl(ctx):
    compiler = None
    if ctx.attr.has_compiler and ctx.attr._flag[BuildSettingInfo].value:
        compiler = ctx.actions.declare_file(ctx.label.name + ".aot")
        ctx.actions.write(compiler, "")
    return [
        DefaultInfo(files = depset([compiler] if compiler else [])),
        platform_common.ToolchainInfo(
            dart_reload_compiler = compiler,
            flutter_sdk_info = struct(dart_sdk_version = _DART_VERSION),
        ),
    ]

_sdk = rule(
    implementation = _sdk_impl,
    attrs = {
        "has_compiler": attr.bool(),
        "_flag": attr.label(default = "@rules_dart//dart:reload_compiler"),
    },
    doc = "A Flutter toolchain whose Dart SDK has a reload compiler, or none.",
)

def _config(toolchain):
    return {"//command_line_option:extra_toolchains": [str(Label("//flutter/tests:" + toolchain))]}

def _outputs(env):
    target = analysistest.target_under_test(env)
    written = [a for a in analysistest.target_actions(env) if a.mnemonic == "FileWrite"]
    return target[DefaultInfo].files.to_list(), json.decode(written[0].content)

def _built_impl(ctx):
    env = analysistest.begin(ctx)
    files, record = _outputs(env)
    asserts.equals(env, ["reload_compiler.json", "_reload_compiler_sdk.aot"], [f.basename for f in files])
    asserts.equals(env, {"compiler": files[-1].path, "dartVersion": _DART_VERSION}, record)
    return analysistest.end(env)

_built_test = analysistest.make(_built_impl, config_settings = _config("_reload_compiler_toolchain"))

def _none_impl(ctx):
    env = analysistest.begin(ctx)
    files, record = _outputs(env)
    asserts.equals(env, ["reload_compiler.json"], [f.basename for f in files])
    asserts.equals(env, {"compiler": None, "dartVersion": _DART_VERSION}, record)
    return analysistest.end(env)

_none_test = analysistest.make(_none_impl, config_settings = _config("_no_reload_compiler_toolchain"))

def _off_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, [], analysistest.target_under_test(env)[DefaultInfo].files.to_list())
    return analysistest.end(env)

_off_test = analysistest.make(_off_impl)

def reload_compiler_test_suite(name):
    """Fixtures and tests.

    Args:
        name: The test suite name.
    """
    for sdk, has_compiler in [("_reload_compiler", True), ("_no_reload_compiler", False)]:
        _sdk(name = sdk + "_sdk", has_compiler = has_compiler, tags = ["manual"])
        native.toolchain(
            name = sdk + "_toolchain",
            toolchain = sdk + "_sdk",
            toolchain_type = "//flutter:toolchain_type",
        )
    _built_test(name = name + "_built", target_under_test = "//flutter/private:reload_compiler")
    _none_test(name = name + "_none", target_under_test = "//flutter/private:reload_compiler")
    _off_test(name = name + "_off", target_under_test = ":_reload_compiler_sdk")
    native.test_suite(name = name, tests = [name + "_built", name + "_none", name + "_off"])
