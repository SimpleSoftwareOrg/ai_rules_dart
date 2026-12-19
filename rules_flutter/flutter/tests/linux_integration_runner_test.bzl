"""Regression test for the Linux integration-test runner compile path.

`compile_linux_runner` takes its runner, registrant and plugin inputs as one
struct per clump. The Linux integration-test caller once built
`struct(srcs = ...)` with no `hdrs`, so analysis of every
`flutter_integration_test(platform = "linux")` target failed with `'struct'
value has no field or method 'hdrs'` — a caller the unit tests never reached
because they only built `e2e/hello_world`. The analysis test below analyses
such a target, so this caller is covered without a display or device.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:defs.bzl", "flutter_integration_test")
load(
    "//flutter/private:flutter_linux_application.bzl",
    "linux_plugin_inputs",
    "linux_registrant_inputs",
    "linux_runner_inputs",
)
load(
    "//flutter/private:flutter_windows_application.bzl",
    "windows_plugin_inputs",
    "windows_registrant_inputs",
    "windows_runner_inputs",
)
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_LINUX_ONLY = ["@platforms//os:linux"]

_DBG = {
    "//command_line_option:compilation_mode": "dbg",
    str(Label("//flutter:profile")): False,
}

def _linux_runner_defaults_test_impl(ctx):
    env = unittest.begin(ctx)
    runner = linux_runner_inputs(["runner.cc"])
    asserts.equals(env, ["runner.cc"], runner.srcs)
    asserts.equals(env, [], runner.hdrs)
    registrant = linux_registrant_inputs(["registrant.cc"], ["registrant.h"])
    asserts.equals(env, ["registrant.cc"], registrant.srcs)
    asserts.equals(env, ["registrant.h"], registrant.hdrs)
    plugins = linux_plugin_inputs(["plugin.cc"])
    asserts.equals(env, ["plugin.cc"], plugins.srcs)
    asserts.equals(env, [], plugins.hdrs)
    asserts.equals(env, [], plugins.include_dirs)
    return unittest.end(env)

def _windows_runner_defaults_test_impl(ctx):
    env = unittest.begin(ctx)
    runner = windows_runner_inputs(["runner.cpp"])
    asserts.equals(env, ["runner.cpp"], runner.srcs)
    asserts.equals(env, [], runner.hdrs)
    registrant = windows_registrant_inputs(["registrant.cc"], ["registrant.h"])
    asserts.equals(env, ["registrant.cc"], registrant.srcs)
    asserts.equals(env, ["registrant.h"], registrant.hdrs)
    plugins = windows_plugin_inputs(["plugin.cpp"])
    asserts.equals(env, ["plugin.cpp"], plugins.srcs)
    asserts.equals(env, [], plugins.hdrs)
    asserts.equals(env, [], plugins.include_dirs)
    return unittest.end(env)

def _linux_integration_runner_compiles_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    mnemonics = [a.mnemonic for a in actions]
    asserts.true(
        env,
        "CppCompile" in mnemonics,
        "the Linux integration test must compile its GTK runner, got %s" % (mnemonics,),
    )
    asserts.false(
        env,
        "SolibSymlink" in mnemonics,
        "the Linux integration test runner must not stage _solib_ symlinks, got %s" % (mnemonics,),
    )
    compile_actions = [a for a in actions if a.mnemonic == "CppCompile"]
    asserts.true(
        env,
        any(["-fPIE" in a.argv for a in compile_actions]),
        "the Linux integration test runner must compile with -fPIE",
    )
    for compile_action in compile_actions:
        compile_paths = [f.path for f in compile_action.inputs.to_list()]
        bad_so = [
            p
            for p in compile_paths
            if ("sysroot" in p and (p.endswith(".so") or ".so." in p)) or p.endswith("/libflutter_linux_gtk.so")
        ]
        asserts.equals(
            env,
            [],
            bad_so,
            "CppCompile must not take sysroot or engine .so inputs, got %r" % (bad_so,),
        )
    link_actions = [a for a in actions if a.mnemonic == "CppLink"]
    asserts.equals(env, 1, len(link_actions), "expected one CppLink action, got %s" % (mnemonics,))
    if link_actions:
        link_argv = link_actions[0].argv
        link_paths = [f.path for f in link_actions[0].inputs.to_list()]
        bad_headers = [
            p
            for p in link_paths
            if p.endswith(".h") or "/x11_include/" in p or ("sysroot" in p and "/include/" in p)
        ]
        asserts.equals(
            env,
            [],
            bad_headers,
            "CppLink must not take header or sysroot include inputs, got %r" % (bad_headers,),
        )
        for flag in ["-pie", "-Wl,--build-id=sha1", "-Wl,-rpath,$ORIGIN/lib"]:
            asserts.true(
                env,
                flag in link_argv,
                "expected %r in CppLink argv, got %r" % (flag, link_argv),
            )
        asserts.true(
            env,
            any([arg.endswith("/libflutter_linux_gtk.so") for arg in link_argv]),
            "expected libflutter_linux_gtk.so by path in CppLink argv, got %r" % (link_argv,),
        )
        bad_args = [a for a in link_argv if "_solib_" in a or ".runfiles" in a]
        asserts.equals(
            env,
            [],
            bad_args,
            "expected no _solib_ or .runfiles args in CppLink argv, got %r" % (bad_args,),
        )
    asserts.true(
        env,
        "CppLink" in mnemonics,
        "the Linux integration test must link its GTK runner, got %s" % (mnemonics,),
    )
    link = [a for a in analysistest.target_actions(env) if a.mnemonic == "CppLink"][0]
    asserts.true(
        env,
        "-Wl,--allow-shlib-undefined" in link.argv,
        "CppLink must pass -Wl,--allow-shlib-undefined for Chromium sysroot stubs, got %s" % (link.argv,),
    )
    asserts.true(
        env,
        any([arg.startswith("-Wl,-rpath-link,") for arg in link.argv]),
        "CppLink must pass -Wl,-rpath-link for the Chromium sysroot, got %s" % (link.argv,),
    )
    asserts.true(
        env,
        "FlutterLinuxBundle" in mnemonics,
        "the Linux integration test must assemble its desktop bundle, got %s" % (mnemonics,),
    )
    bundle = [a for a in actions if a.mnemonic == "FlutterLinuxBundle"][0]
    asserts.true(
        env,
        len(bundle.argv) >= 2 and (bundle.argv[0].endswith("/bundle_app") or bundle.argv[0].endswith("/bundle_app.exe")),
        "expected FlutterLinuxBundle argv[0] to invoke bundle_app directly, got %r" % (bundle.argv,),
    )
    if len(bundle.argv) >= 2:
        asserts.equals(env, "--config", bundle.argv[1])
    asserts.false(
        env,
        any(["bundle_app.dill" in arg for arg in bundle.argv]),
        "expected no bundle_app.dill in FlutterLinuxBundle argv, got %r" % (bundle.argv,),
    )
    bundle_inputs = [f.basename for f in bundle.inputs.to_list()]
    bundle_input_paths = [f.path for f in bundle.inputs.to_list()]
    asserts.true(env, "libflutter_linux_gtk.so" in bundle_inputs, "expected libflutter_linux_gtk.so in bundle inputs, got %r" % (bundle_inputs,))
    asserts.equals(
        env,
        [],
        [p for p in bundle_input_paths if p.endswith(".h")],
        "expected no C header files in FlutterLinuxBundle inputs",
    )
    asserts.equals(
        env,
        [],
        [p for p in bundle_input_paths if p.endswith("/bundle_app.dill") or "/dart-sdk/" in p],
        "expected no bundle_app.dill or Dart VM runtime in FlutterLinuxBundle inputs",
    )
    return analysistest.end(env)

_linux_runner_defaults_test = unittest.make(_linux_runner_defaults_test_impl)
_windows_runner_defaults_test = unittest.make(_windows_runner_defaults_test_impl)
_linux_integration_runner_compiles_test = analysistest.make(
    _linux_integration_runner_compiles_test_impl,
    config_settings = _DBG,
)

def linux_integration_runner_test_suite(name):
    """Fixtures and tests for the Linux integration-test runner compile path.

    Args:
        name: The test suite name.
    """
    flutter_integration_test(
        name = "_linux_it_under_test",
        package_name = "linux_integration_runner_fixture",
        platform = "linux",
        srcs = ["linux_integration_runner_fixture.dart"],
        deps = ["//flutter/tests/linux_integration_dep:flutter_test_dep"],
        target_compatible_with = _LINUX_ONLY,
        tags = ["manual"],
    )
    _linux_integration_runner_compiles_test(
        name = name + "_compiles",
        target_under_test = ":_linux_it_under_test",
        target_compatible_with = _LINUX_ONLY,
    )
    small_unittest_suite(
        name + "_unit",
        _linux_runner_defaults_test,
        _windows_runner_defaults_test,
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_compiles",
        ],
    )
