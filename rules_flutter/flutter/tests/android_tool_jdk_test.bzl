"""Tests of the Android tool minimum JDK constant and Starlark transition (#474)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter/private:constants.bzl", "ANDROID_TOOL_MIN_JDK")
load("//flutter/private/android_model:rules.bzl", "android_tool_jdk_settings", "rdf_android_sign_args", "rdf_android_test", "rdf_android_tool")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _jdk_probe_impl(ctx):
    runtime = ctx.toolchains["@bazel_tools//tools/jdk:runtime_toolchain_type"].java_runtime
    exe = ctx.actions.declare_file("%s_jdk%s" % (ctx.label.name, runtime.version))
    ctx.actions.write(exe, "#!/bin/sh\nexit 0\n", is_executable = True)
    return [
        DefaultInfo(executable = exe, files = depset([exe]), runfiles = ctx.runfiles([exe])),
    ]

_jdk_probe = rule(
    implementation = _jdk_probe_impl,
    executable = True,
    toolchains = ["@bazel_tools//tools/jdk:runtime_toolchain_type"],
)

def _exec_consumer_impl(ctx):
    return [
        DefaultInfo(
            files = ctx.attr.tool[DefaultInfo].files,
            runfiles = ctx.attr.tool[DefaultInfo].default_runfiles,
        ),
    ]

_exec_consumer = rule(
    implementation = _exec_consumer_impl,
    attrs = {
        "tool": attr.label(
            executable = True,
            cfg = "exec",
            mandatory = True,
        ),
    },
)

def _data_stub_impl(ctx):
    f = ctx.actions.declare_file(ctx.label.name + ".txt")
    ctx.actions.write(f, "data\n")
    return [DefaultInfo(files = depset([f]))]

_data_stub = rule(implementation = _data_stub_impl)

def _settings_unit_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, 17, ANDROID_TOOL_MIN_JDK)

    # Bazel defaults and older JDKs (8, 11, 16) in exec config -> remotejdk_17.
    asserts.equals(
        env,
        {"//command_line_option:java_language_version": "17", "//command_line_option:java_runtime_version": "remotejdk_17"},
        android_tool_jdk_settings("", "remotejdk_11", "remotejdk_11"),
    )
    asserts.equals(
        env,
        {"//command_line_option:java_language_version": "17", "//command_line_option:java_runtime_version": "remotejdk_17"},
        android_tool_jdk_settings("8", "remotejdk_8", "remotejdk_8"),
    )
    asserts.equals(
        env,
        {"//command_line_option:java_language_version": "17", "//command_line_option:java_runtime_version": "remotejdk_17"},
        android_tool_jdk_settings("11", "remotejdk_11", "remotejdk_11"),
    )
    asserts.equals(
        env,
        {"//command_line_option:java_language_version": "17", "//command_line_option:java_runtime_version": "remotejdk_17"},
        android_tool_jdk_settings("16", "16", "16"),
    )

    # Bazel defaults in target config: runtime is "local_jdk" while tool_runtime is "remotejdk_11".
    asserts.equals(
        env,
        {"//command_line_option:java_language_version": "17", "//command_line_option:java_runtime_version": "remotejdk_17"},
        android_tool_jdk_settings("", "local_jdk", "remotejdk_11"),
    )

    # Target config reuses user's --tool_java_runtime_version when >= 17 (including 17, 21, 25).
    asserts.equals(
        env,
        {"//command_line_option:java_language_version": "17", "//command_line_option:java_runtime_version": "remotejdk_17"},
        android_tool_jdk_settings("", "local_jdk", "remotejdk_17"),
    )
    asserts.equals(
        env,
        {"//command_line_option:java_language_version": "17", "//command_line_option:java_runtime_version": "remotejdk_25"},
        android_tool_jdk_settings("", "local_jdk", "remotejdk_25"),
    )

    # Existing .bazelrc values >= 17 are preserved unchanged.
    asserts.equals(
        env,
        {"//command_line_option:java_language_version": "17", "//command_line_option:java_runtime_version": "remotejdk_17"},
        android_tool_jdk_settings("17", "remotejdk_17", "remotejdk_17"),
    )
    asserts.equals(
        env,
        {"//command_line_option:java_language_version": "17", "//command_line_option:java_runtime_version": "17"},
        android_tool_jdk_settings("17", "17", "17"),
    )
    asserts.equals(
        env,
        {"//command_line_option:java_language_version": "21", "//command_line_option:java_runtime_version": "remotejdk_21"},
        android_tool_jdk_settings("21", "remotejdk_21", "remotejdk_21"),
    )
    asserts.equals(
        env,
        {"//command_line_option:java_language_version": "25", "//command_line_option:java_runtime_version": "remotejdk_25"},
        android_tool_jdk_settings("25", "remotejdk_25", "remotejdk_25"),
    )

    # Explicit --tool_java_runtime_version=local_jdk is preserved in both exec and target configs.
    asserts.equals(
        env,
        {"//command_line_option:java_language_version": "17", "//command_line_option:java_runtime_version": "local_jdk"},
        android_tool_jdk_settings("17", "local_jdk", "local_jdk"),
    )
    return unittest.end(env)

_settings_unit_test = unittest.make(_settings_unit_test_impl)

def _check_jdk_version_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    target = analysistest.target_under_test(env)
    exe_files = target[DefaultInfo].files.to_list()
    asserts.true(env, len(exe_files) == 1, "expected one output executable: %s" % exe_files)
    symlink_actions = [a for a in actions if a.outputs.to_list() == exe_files]
    asserts.equals(env, 1, len(symlink_actions), "expected one symlink action for %s in %s" % (exe_files, actions))

    # Verify both the non-transitioned data dep and the transitioned probe binary
    # (whose output filename embeds the resolved JavaRuntimeInfo.version).
    action_inputs = symlink_actions[0].inputs.to_list()
    asserts.true(
        env,
        len(action_inputs) == 1 and action_inputs[0].basename.endswith(ctx.attr.expected_jdk_suffix),
        "expected symlink input ending with %s, got %s" % (ctx.attr.expected_jdk_suffix, action_inputs),
    )
    runfiles = target[DefaultInfo].default_runfiles.files.to_list()
    asserts.true(
        env,
        any([f.basename.endswith(".txt") for f in runfiles]),
        "expected data file in runfiles: %s" % runfiles,
    )
    asserts.true(
        env,
        any([f.basename.endswith(ctx.attr.expected_jdk_suffix) for f in runfiles]),
        "expected probe with %s in runfiles: %s" % (ctx.attr.expected_jdk_suffix, runfiles),
    )
    return analysistest.end(env)

_default_target_config_test = analysistest.make(
    _check_jdk_version_impl,
    attrs = {"expected_jdk_suffix": attr.string(mandatory = True)},
    config_settings = {
        "//command_line_option:java_language_version": "11",
        "//command_line_option:java_runtime_version": "local_jdk",
        "//command_line_option:tool_java_language_version": "11",
        "//command_line_option:tool_java_runtime_version": "remotejdk_11",
    },
)

def _check_exec_jdk_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    files = target[DefaultInfo].files.to_list()
    asserts.equals(env, 1, len(files), "expected one exec tool file: %s" % files)
    asserts.true(env, "-exec" in files[0].path, "expected exec configuration path: %s" % files[0].path)
    runfiles = target[DefaultInfo].default_runfiles.files.to_list()
    asserts.true(
        env,
        any([f.basename.endswith(ctx.attr.expected_jdk_suffix) for f in runfiles]),
        "expected probe with %s in exec runfiles: %s" % (ctx.attr.expected_jdk_suffix, runfiles),
    )
    return analysistest.end(env)

_exec_default_test = analysistest.make(
    _check_exec_jdk_impl,
    attrs = {"expected_jdk_suffix": attr.string(mandatory = True)},
    config_settings = {
        "//command_line_option:tool_java_language_version": "11",
        "//command_line_option:tool_java_runtime_version": "remotejdk_11",
    },
)

_exec_21_test = analysistest.make(
    _check_exec_jdk_impl,
    attrs = {"expected_jdk_suffix": attr.string(mandatory = True)},
    config_settings = {
        "//command_line_option:tool_java_language_version": "21",
        "//command_line_option:tool_java_runtime_version": "remotejdk_21",
    },
)

_exec_25_test = analysistest.make(
    _check_exec_jdk_impl,
    attrs = {"expected_jdk_suffix": attr.string(mandatory = True)},
    config_settings = {
        "//command_line_option:tool_java_language_version": "25",
        "//command_line_option:tool_java_runtime_version": "remotejdk_25",
    },
)

def _check_sign_args_config_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    exe_files = target[DefaultInfo].files.to_list()
    asserts.equals(env, 1, len(exe_files), "expected one executable: %s" % exe_files)
    outer_cfg = exe_files[0].path.split("/bin/")[0]
    runfiles = target[DefaultInfo].default_runfiles.files.to_list()
    data_files = [f for f in runfiles if f.basename.endswith(".txt")]
    sign_files = [f for f in runfiles if f.basename.endswith(".sign_args")]
    probe_files = [f for f in runfiles if f.basename.endswith("_jdk17")]
    asserts.equals(env, 1, len(data_files), "expected one data file: %s" % runfiles)
    asserts.equals(env, 1, len(sign_files), "expected one .sign_args file: %s" % runfiles)
    asserts.equals(env, 1, len(probe_files), "expected one _jdk17 probe: %s" % runfiles)

    # Data and .sign_args stay in the outer caller config (never duplicated in the JDK transition).
    asserts.equals(env, outer_cfg, data_files[0].path.split("/bin/")[0])
    asserts.equals(env, outer_cfg, sign_files[0].path.split("/bin/")[0])
    asserts.true(
        env,
        probe_files[0].path.split("/bin/")[0] != outer_cfg,
        "expected transitioned probe config != caller config %s" % outer_cfg,
    )
    return analysistest.end(env)

_sign_args_no_transition_test = analysistest.make(
    _check_sign_args_config_impl,
    config_settings = {
        "//command_line_option:java_language_version": "11",
        "//command_line_option:java_runtime_version": "local_jdk",
        "//command_line_option:tool_java_language_version": "11",
        "//command_line_option:tool_java_runtime_version": "remotejdk_11",
    },
)

def android_tool_jdk_test_suite(name):
    """Defines unit and analysis tests for the Android tool JDK transition.

    Args:
      name: The test_suite target name.
    """
    small_unittest_suite(name + "_unit", _settings_unit_test)

    _jdk_probe(name = name + "_probe", tags = ["manual"])
    _data_stub(name = name + "_data", tags = ["manual"])
    rdf_android_tool(
        name = name + "_wrapped",
        binary = ":" + name + "_probe",
        data = [":" + name + "_data"],
        tags = ["manual"],
    )
    rdf_android_sign_args(
        name = name + "_sign_args",
        args_list = ["--apk", "app.apk=$(rootpath :" + name + "_data)"],
        data = [":" + name + "_data"],
        tags = ["manual"],
    )
    rdf_android_tool(
        name = name + "_sign_wrapped",
        binary = ":" + name + "_probe",
        data = [":" + name + "_data", ":" + name + "_sign_args"],
        tags = ["manual"],
    )
    _exec_consumer(
        name = name + "_exec_consumer",
        tool = ":" + name + "_wrapped",
        tags = ["manual"],
    )
    rdf_android_test(
        name = name + "_wrapped_test",
        size = "small",
        binary = ":" + name + "_probe",
        data = [":" + name + "_data"],
        tags = ["manual"],
    )

    _default_target_config_test(
        name = name + "_target_default",
        size = "small",
        expected_jdk_suffix = "_jdk17",
        target_under_test = ":" + name + "_wrapped",
    )
    _sign_args_no_transition_test(
        name = name + "_sign_data_caller_config",
        size = "small",
        target_under_test = ":" + name + "_sign_wrapped",
    )
    _default_target_config_test(
        name = name + "_test_target_default",
        size = "small",
        expected_jdk_suffix = "_jdk17",
        target_under_test = ":" + name + "_wrapped_test",
    )
    _exec_default_test(
        name = name + "_exec_default",
        size = "small",
        expected_jdk_suffix = "_jdk17",
        target_under_test = ":" + name + "_exec_consumer",
    )
    _exec_21_test(
        name = name + "_exec_21",
        size = "small",
        expected_jdk_suffix = "_jdk21",
        target_under_test = ":" + name + "_exec_consumer",
    )
    _exec_25_test(
        name = name + "_exec_25",
        size = "small",
        expected_jdk_suffix = "_jdk25",
        target_under_test = ":" + name + "_exec_consumer",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_target_default",
            ":" + name + "_sign_data_caller_config",
            ":" + name + "_test_target_default",
            ":" + name + "_exec_default",
            ":" + name + "_exec_21",
            ":" + name + "_exec_25",
        ],
    )
