"""Analysis tests that `flutter_linux_app` ignores a stale committed registrant.

`flutter_linux_app` generates the plugin registrant from the plugins of
`application` by default (#454). The fixture package holds a committed
`linux/flutter/generated_plugin_registrant.{cc,h}` that registers no plugin,
beside an application with a native Linux plugin. These tests assert that the
default compiles the generated files and that `generated_registrant = False`
compiles the committed pair and runs the registrant check.

The Windows equivalent is covered by `e2e/windows_example/stale_registrant`
on Windows CI: the root workspace registers no Windows-targeting C++ toolchain,
so `flutter_windows_app` cannot be analysed for a Windows target platform on a
Linux host.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

_LINUX_X64 = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
}

def _compile_inputs(env):
    inputs = []
    compile_args = []
    for action in analysistest.target_actions(env):
        if action.mnemonic == "CppCompile":
            inputs.extend([f.short_path for f in action.inputs.to_list()])
            compile_args.extend(action.argv or [])
    return inputs, compile_args

def _has_ending(paths, suffix):
    return [p for p in paths if p.endswith(suffix)]

def _registrant_check_args(env):
    checks = [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterRegistrantCheck"]
    args = []
    for action in checks:
        args.extend(action.argv or [])
    return checks, args

def _linux_generated_runner_impl(ctx):
    env = analysistest.begin(ctx)
    inputs, args = _compile_inputs(env)
    generated = _has_ending(inputs, "/__linux_app_registrant/flutter/generated_plugin_registrant.cc")
    asserts.true(env, len(generated) > 0, "expected the generated registrant in compile inputs: %r" % inputs)
    committed = _has_ending(inputs, "/linux/flutter/generated_plugin_registrant.cc")
    asserts.equals(env, [], committed, "the committed stale registrant must not be compiled")
    includes = [a for a in args if a.endswith("__linux_app_registrant")]
    asserts.true(env, len(includes) > 0, "expected the generated registrant directory on the include path: %r" % args)
    checks, _ = _registrant_check_args(env)
    asserts.equals(env, [], checks, "a generated registrant needs no registrant check")
    return analysistest.end(env)

def _linux_generated_registrant_impl(ctx):
    env = analysistest.begin(ctx)
    writes = [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic == "FileWrite" and
           a.outputs.to_list()[0].short_path.endswith("/__linux_app_registrant/flutter/generated_plugin_registrant.cc")
    ]
    asserts.equals(env, 1, len(writes), "expected one generated Linux registrant write")
    if writes:
        content = writes[0].content
        asserts.true(env, "stale_linux_plugin_register_with_registrar" in content, content)
        asserts.true(env, '"StaleLinuxPlugin"' in content, content)
    return analysistest.end(env)

def _linux_committed_runner_impl(ctx):
    env = analysistest.begin(ctx)
    inputs, _ = _compile_inputs(env)
    committed = _has_ending(inputs, "/linux/flutter/generated_plugin_registrant.cc")
    asserts.true(env, len(committed) > 0, "expected the committed registrant in compile inputs: %r" % inputs)
    generated = _has_ending(inputs, "/__linux_app_committed_registrant/flutter/generated_plugin_registrant.cc")
    asserts.equals(env, [], generated, "generated_registrant = False must not generate a registrant")
    checks, args = _registrant_check_args(env)
    asserts.equals(env, 1, len(checks), "expected the committed registrant to be checked")
    asserts.true(
        env,
        "stale_linux_plugin=stale_linux_plugin_register_with_registrar" in args,
        "expected the check to name the plugin: %r" % args,
    )
    return analysistest.end(env)

_linux_generated_runner_test = analysistest.make(
    _linux_generated_runner_impl,
    config_settings = _LINUX_X64,
)
_linux_generated_registrant_test = analysistest.make(
    _linux_generated_registrant_impl,
    config_settings = _LINUX_X64,
)
_linux_committed_runner_test = analysistest.make(
    _linux_committed_runner_impl,
    config_settings = _LINUX_X64,
)

def stale_registrant_test_suite(name):
    """Defines the stale desktop registrant analysis tests.

    Args:
        name: Name of the generated Bazel `test_suite`.
    """
    _linux_generated_runner_test(
        name = name + "_linux_runner_generated",
        target_compatible_with = ["@platforms//os:linux"],
        target_under_test = ":__linux_app_runner",
    )
    _linux_generated_registrant_test(
        name = name + "_linux_registrant_generated",
        target_compatible_with = ["@platforms//os:linux"],
        target_under_test = ":__linux_app_registrant",
    )
    _linux_committed_runner_test(
        name = name + "_linux_runner_committed",
        target_compatible_with = ["@platforms//os:linux"],
        target_under_test = ":__linux_app_committed_runner",
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_linux_runner_generated",
            ":" + name + "_linux_registrant_generated",
            ":" + name + "_linux_runner_committed",
        ],
    )
