"""Analysis and unit tests for AOT kernel `--target-os` and `--delete-tostring-package-uri` flags.

Pins that:
- `flutter_application` and `flutter_aot_target` pass `--target-os <os>` and
  `--delete-tostring-package-uri=dart:ui` / `=package:flutter` in release and
  profile AOT builds;
- `flutter_kernel_target` with `aot = True` and no `target_platform` passes the
  `--delete-tostring-package-uri` flags in release and profile, and omits
  `--target-os`;
- `flutter_kernel_target(aot = True)` in `-c dbg` (`mode == "debug"`) omits
  both `--target-os` and `--delete-tostring-package-uri`;
- debug (`not aot`) compiles (`flutter_application`, `flutter_kernel_target`,
  `flutter_aot_target`) never emit `--target-os` or
  `--delete-tostring-package-uri`;
- `flutter_integration_test` (`linux` and `android`, including `defines_files`)
  passes the same AOT kernel flags in release/profile and omits them in debug.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter:defs.bzl", "flutter_application", "flutter_integration_test")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE", "aot_kernel_frontend_flags")
load("//flutter/private:flutter_aot_target.bzl", "flutter_aot_target")
load("//flutter/private:flutter_kernel_target.bzl", "flutter_kernel_target")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")
load(":android_app_stub.bzl", "stub_android_app")
load(":aot_kernel_inspect.bzl", "AotKernelInspectInfo", "aot_kernel_inspect_aspect")

visibility(["//flutter/tests/..."])

_PACKAGE = "aot_kernel_flags_fixture"
_MAIN = "lib/language_version_main.dart"
_LINUX_ONLY = ["@platforms//os:linux"]

_DELETE_TOSTRING_FLAGS = (
    "--delete-tostring-package-uri=dart:ui",
    "--delete-tostring-package-uri=package:flutter",
)

_OPT = {
    "//command_line_option:compilation_mode": "opt",
    str(Label("//flutter:profile")): False,
}

_PROFILE = {
    "//command_line_option:compilation_mode": "opt",
    str(Label("//flutter:profile")): True,
}

_DBG = {
    "//command_line_option:compilation_mode": "dbg",
    str(Label("//flutter:profile")): False,
}

_OPT_LINUX = _OPT | {
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
}

_OPT_ANDROID = _OPT | {
    "//command_line_option:platforms": str(Label("//flutter/platforms:android_arm64")),
}

_PROFILE_LINUX = _PROFILE | {
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
}

_DBG_ANDROID = _DBG | {
    "//command_line_option:platforms": str(Label("//flutter/platforms:android_arm64")),
}

def _unit_aot_flags_test_impl(ctx):
    """`aot_kernel_frontend_flags` emits the expected flags per mode, aot, and platform."""
    env = unittest.begin(ctx)

    for os in ("android", "ios", "linux", "macos", "windows"):
        for mode in ("profile", "release"):
            asserts.equals(
                env,
                [
                    "--target-os",
                    os,
                    "--delete-tostring-package-uri=dart:ui",
                    "--delete-tostring-package-uri=package:flutter",
                ],
                aot_kernel_frontend_flags(mode, True, os),
                "mode=%s os=%s" % (mode, os),
            )

    # Without a target_platform (or with a non-AOT platform like "web"), omit --target-os.
    for mode in ("profile", "release"):
        asserts.equals(
            env,
            list(_DELETE_TOSTRING_FLAGS),
            aot_kernel_frontend_flags(mode, True, None),
            "mode=%s target_platform=None" % mode,
        )
        asserts.equals(
            env,
            list(_DELETE_TOSTRING_FLAGS),
            aot_kernel_frontend_flags(mode, True, "web"),
            "mode=%s target_platform=web" % mode,
        )

    # Debug mode with aot=True (e.g. flutter_kernel_target(aot=True) in -c dbg)
    # does not strip toString() bodies.
    asserts.equals(env, [], aot_kernel_frontend_flags("debug", True, None))
    asserts.equals(env, ["--target-os", "linux"], aot_kernel_frontend_flags("debug", True, "linux"))

    # Non-AOT compiles never emit either flag.
    for mode in ("debug", "profile", "release"):
        for os in (None, "linux", "android"):
            asserts.equals(
                env,
                [],
                aot_kernel_frontend_flags(mode, False, os),
                "aot=False mode=%s os=%s" % (mode, os),
            )

    return unittest.end(env)

_unit_aot_flags_test = unittest.make(_unit_aot_flags_test_impl)

def _kernel_compile_action(env):
    target = analysistest.target_under_test(env)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterKernelCompile"]
    if not actions and AotKernelInspectInfo in target:
        actions = [a for a in target[AotKernelInspectInfo].kernel_actions if a.mnemonic == "FlutterKernelCompile"]
    asserts.equals(env, 1, len(actions), "expected one FlutterKernelCompile action, got %s" % ([a.mnemonic for a in analysistest.target_actions(env)],))
    return actions[0] if actions else None

def _assert_has_target_os(env, argv, expected_os):
    asserts.true(
        env,
        "--target-os" in argv,
        "expected --target-os in argv: %r" % (argv,),
    )
    if "--target-os" in argv:
        idx = argv.index("--target-os")
        asserts.true(
            env,
            idx + 1 < len(argv) and argv[idx + 1] == expected_os,
            "expected `--target-os %s`, got %r" % (expected_os, argv[idx:idx + 2]),
        )

def _assert_no_target_os(env, argv):
    asserts.false(
        env,
        any([a == "--target-os" or a.startswith("--target-os=") for a in argv]),
        "did not expect --target-os in argv: %r" % (argv,),
    )

def _assert_has_delete_tostring(env, argv):
    for flag in _DELETE_TOSTRING_FLAGS:
        asserts.true(env, flag in argv, "expected %s in argv: %r" % (flag, argv))

def _assert_no_delete_tostring(env, argv):
    asserts.false(
        env,
        any(["delete-tostring-package-uri" in a for a in argv]),
        "did not expect --delete-tostring-package-uri in argv: %r" % (argv,),
    )

def _aot_kernel_with_os_test_impl(ctx):
    """AOT kernel compile with a supported target_platform passes --target-os and --delete-tostring-package-uri."""
    env = analysistest.begin(ctx)
    action = _kernel_compile_action(env)
    if action:
        _assert_has_target_os(env, action.argv, ctx.attr.expected_os)
        _assert_has_delete_tostring(env, action.argv)
    return analysistest.end(env)

def _aot_kernel_no_os_test_impl(ctx):
    """AOT `flutter_kernel_target` without target_platform strips toString in opt/profile and omits --target-os."""
    env = analysistest.begin(ctx)
    action = _kernel_compile_action(env)
    if action:
        _assert_no_target_os(env, action.argv)
        _assert_has_delete_tostring(env, action.argv)
    return analysistest.end(env)

def _aot_kernel_dbg_mode_test_impl(ctx):
    """`flutter_kernel_target(aot = True)` in `-c dbg` omits both --target-os and --delete-tostring-package-uri."""
    env = analysistest.begin(ctx)
    action = _kernel_compile_action(env)
    if action:
        _assert_no_target_os(env, action.argv)
        _assert_no_delete_tostring(env, action.argv)
    return analysistest.end(env)

def _debug_no_aot_flags_test_impl(ctx):
    """Non-AOT (`-c dbg`) compiles never emit --target-os or --delete-tostring-package-uri."""
    env = analysistest.begin(ctx)
    actions = [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic in ("FlutterKernelCompile", "DartKernel", "DartKernelLink")
    ]
    asserts.true(env, len(actions) > 0, "expected at least one kernel action")
    for action in actions:
        _assert_no_target_os(env, action.argv)
        _assert_no_delete_tostring(env, action.argv)
    return analysistest.end(env)

_release_linux_test = analysistest.make(
    _aot_kernel_with_os_test_impl,
    attrs = {"expected_os": attr.string(mandatory = True)},
    config_settings = _OPT_LINUX,
)
_release_android_test = analysistest.make(
    _aot_kernel_with_os_test_impl,
    attrs = {"expected_os": attr.string(mandatory = True)},
    config_settings = _OPT_ANDROID,
    extra_target_under_test_aspects = [aot_kernel_inspect_aspect],
)
_profile_linux_test = analysistest.make(
    _aot_kernel_with_os_test_impl,
    attrs = {"expected_os": attr.string(mandatory = True)},
    config_settings = _PROFILE_LINUX,
)
_kernel_target_release_test = analysistest.make(_aot_kernel_no_os_test_impl, config_settings = _OPT)
_kernel_target_profile_test = analysistest.make(_aot_kernel_no_os_test_impl, config_settings = _PROFILE)
_kernel_target_aot_dbg_test = analysistest.make(_aot_kernel_dbg_mode_test_impl, config_settings = _DBG)
_debug_host_test = analysistest.make(_debug_no_aot_flags_test_impl, config_settings = _DBG)
_debug_android_test = analysistest.make(_debug_no_aot_flags_test_impl, config_settings = _DBG_ANDROID)

def aot_kernel_flags_test_suite(name):
    """Declares unit and analysis tests for AOT kernel flags.

    Args:
      name: Name of the test_suite target and prefix of its member tests.
    """
    write_file(
        name = "_aot_kernel_flags_defines_json",
        out = "_aot_kernel_flags_defines.json",
        content = ['{"FOO": "bar"}'],
        tags = ["manual"],
    )
    flutter_application(
        name = "_aot_kernel_flags_app",
        package_name = _PACKAGE,
        main = _MAIN,
        tags = ["manual"],
    )
    flutter_aot_target(
        name = "_aot_kernel_flags_aot_target",
        package_name = _PACKAGE,
        main = _MAIN,
        tags = ["manual"],
    )
    flutter_kernel_target(
        name = "_aot_kernel_flags_kernel_target",
        package_name = _PACKAGE,
        main = _MAIN,
        aot = True,
        deps = ["//flutter/tests/flutter_test_analyze_fixture/fake_test_api"],
        tags = ["manual"],
    )
    flutter_kernel_target(
        name = "_aot_kernel_flags_kernel_target_dbg",
        package_name = _PACKAGE,
        main = _MAIN,
        deps = ["//flutter/tests/flutter_test_analyze_fixture/fake_test_api"],
        tags = ["manual"],
    )
    flutter_integration_test(
        name = "_aot_kernel_flags_linux_it",
        package_name = _PACKAGE,
        platform = "linux",
        srcs = ["linux_integration_runner_fixture.dart"],
        deps = ["//flutter/tests/linux_integration_dep:flutter_test_dep"],
        tags = ["manual"],
    )
    flutter_integration_test(
        name = "_aot_kernel_flags_android_it",
        package_name = _PACKAGE,
        android_app = stub_android_app,
        platform = "android",
        srcs = [_MAIN],
        deps = ["//flutter/tests/linux_integration_dep:flutter_test_dep"],
        tags = ["manual"],
    )
    flutter_integration_test(
        name = "_aot_kernel_flags_android_df_it",
        package_name = _PACKAGE,
        android_app = stub_android_app,
        platform = "android",
        srcs = [_MAIN],
        defines_files = [":_aot_kernel_flags_defines_json"],
        deps = ["//flutter/tests/linux_integration_dep:flutter_test_dep"],
        tags = ["manual"],
    )

    tests = []
    small_unittest_suite(name + "_unit", _unit_aot_flags_test)
    tests.append(":" + name + "_unit")

    for target_suffix, tut in [
        ("app", ":_aot_kernel_flags_app"),
        ("aot_target", ":_aot_kernel_flags_aot_target"),
    ]:
        for mode_suffix, rule, expected_os in [
            ("release_linux", _release_linux_test, "linux"),
            ("release_android", _release_android_test, "android"),
            ("profile_linux", _profile_linux_test, "linux"),
        ]:
            t = "%s_%s_%s_test" % (name, target_suffix, mode_suffix)
            rule(
                name = t,
                size = "small",
                target_under_test = tut,
                expected_os = expected_os,
                target_compatible_with = _LINUX_ONLY if expected_os == "linux" else [],
            )
            tests.append(":" + t)
        dbg_t = "%s_%s_debug_test" % (name, target_suffix)
        _debug_host_test(
            name = dbg_t,
            size = "small",
            target_under_test = tut,
            target_compatible_with = HOST_COMPATIBLE,
        )
        tests.append(":" + dbg_t)

    for suffix, rule, tut in [
        ("kernel_target_release", _kernel_target_release_test, ":_aot_kernel_flags_kernel_target"),
        ("kernel_target_profile", _kernel_target_profile_test, ":_aot_kernel_flags_kernel_target"),
        ("kernel_target_aot_dbg", _kernel_target_aot_dbg_test, ":_aot_kernel_flags_kernel_target"),
        ("kernel_target_dbg", _debug_host_test, ":_aot_kernel_flags_kernel_target_dbg"),
    ]:
        t = "%s_%s_test" % (name, suffix)
        rule(
            name = t,
            size = "small",
            target_under_test = tut,
            target_compatible_with = HOST_COMPATIBLE,
        )
        tests.append(":" + t)

    for suffix, tut, rule, expected_os, compat in [
        ("linux_it_release", ":_aot_kernel_flags_linux_it", _release_linux_test, "linux", _LINUX_ONLY),
        ("linux_it_profile", ":_aot_kernel_flags_linux_it", _profile_linux_test, "linux", _LINUX_ONLY),
        ("android_it_release", ":___aot_kernel_flags_android_it_app", _release_android_test, "android", []),
        ("android_df_it_release", ":___aot_kernel_flags_android_df_it_app", _release_android_test, "android", []),
    ]:
        t = "%s_%s_test" % (name, suffix)
        rule(
            name = t,
            size = "small",
            target_under_test = tut,
            expected_os = expected_os,
            target_compatible_with = compat,
        )
        tests.append(":" + t)

    for suffix, tut, rule, compat in [
        ("linux_it_debug", ":_aot_kernel_flags_linux_it", _debug_host_test, _LINUX_ONLY),
        ("android_it_debug", ":___aot_kernel_flags_android_it_app", _debug_android_test, []),
        ("android_df_it_debug", ":___aot_kernel_flags_android_df_it_app", _debug_android_test, []),
    ]:
        t = "%s_%s_test" % (name, suffix)
        rule(
            name = t,
            size = "small",
            target_under_test = tut,
            target_compatible_with = compat,
        )
        tests.append(":" + t)

    native.test_suite(name = name, tests = tests)
