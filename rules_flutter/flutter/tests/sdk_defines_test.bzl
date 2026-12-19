"""Tests for the defines every Flutter compile carries from its SDK (#854).

`flutter build`, `flutter run` and `flutter test` add `FLUTTER_VERSION`,
`FLUTTER_CHANNEL`, `FLUTTER_GIT_URL`, `FLUTTER_FRAMEWORK_REVISION`,
`FLUTTER_ENGINE_REVISION` and `FLUTTER_DART_VERSION` to every compile, and
`package:flutter`'s `FlutterVersion` reads them. The rules add them from the
toolchain (`FlutterSdkInfo.version_defines`) to every compile path: the
whole-program kernel, the debug entry module and its per-flavour fix-ups, a
`flutter_test`'s entry module, and the web compilers. `defines` may not set
them, nor `FLUTTER_ENABLED_FEATURE_FLAGS`, as the stock tool refuses them.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:defs.bzl", "flutter_application", "flutter_test")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:flutter_web_application.bzl", "flutter_web_bundle")
load("//flutter/private:local_sdk.bzl", "version_stamp_attrs")
load(
    "//flutter/private:validation.bzl",
    "FLUTTER_TOOL_DEFINE_KEYS",
    "FLUTTER_VERSION_DEFINE_KEYS",
    "flutter_version_defines",
    "is_valid_dart_define",
)
load("//flutter/private:versions.bzl", "FLUTTER_VERSIONS", "flutter_version_stamp")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_DBG = {"//command_line_option:compilation_mode": "dbg", str(Label("//flutter:profile")): False}
_OPT = {"//command_line_option:compilation_mode": "opt", str(Label("//flutter:profile")): False}

# A Dart plugin is what makes a registrant; with a flavor the app fixes its shared modules up.
_DEPS = ["//flutter/tests/registrant_twin_fixture/app", "//flutter/tests/registrant_twin_fixture/plugin"]
_APP = {
    "track_widget_creation": False,
    "package_name": "inputs_fixture",
    "main": "lib/language_version_main.dart",
    "tags": ["manual"],
    "target_compatible_with": HOST_COMPATIBLE,
}

# -- Unit tests ---------------------------------------------------------------

def _version_defines_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        [
            "FLUTTER_VERSION=3.50.1",
            "FLUTTER_CHANNEL=stable",
            "FLUTTER_GIT_URL=https://github.com/flutter/flutter.git",
            "FLUTTER_FRAMEWORK_REVISION=ae9b586f34",
            "FLUTTER_ENGINE_REVISION=4d35714800",
            "FLUTTER_DART_VERSION=3.14.0",
        ],
        flutter_version_defines(
            version = "3.50.1",
            engine_revision = "4d35714800b9266b6693a58e1225ecd7e9e45ed7",
            dart_version = "3.14.0",
            framework_revision = "ae9b586f34a8443573f82ef57c3bf914a908cbf7",
            channel = "stable",
            git_url = "https://github.com/flutter/flutter.git",
        ),
        "the defines `flutter build` passes for 3.50.1, revisions shortened to 10 characters",
    )
    asserts.equals(
        env,
        ["FLUTTER_VERSION=9.9.9", "FLUTTER_ENGINE_REVISION=0123456789"],
        flutter_version_defines(version = "9.9.9", engine_revision = "0123456789abcdef", dart_version = None),
        "a value the toolchain does not know gives no define",
    )
    return unittest.end(env)

def _reserved_keys_test_impl(ctx):
    env = unittest.begin(ctx)
    for key in FLUTTER_TOOL_DEFINE_KEYS:
        asserts.false(env, is_valid_dart_define(key + "=x"), "%s is the SDK's" % key)
        asserts.false(env, is_valid_dart_define(key), "%s is the SDK's" % key)
    asserts.true(env, is_valid_dart_define("FLUTTER_VERSION_OF_MY_APP=1"), "only the exact keys are reserved")
    asserts.true(env, is_valid_dart_define("FLUTTER_APP_FLAVOR=dev"), "the flavor key is checked against `flavor`")
    return unittest.end(env)

def _version_stamp_test_impl(ctx):
    env = unittest.begin(ctx)
    for version, entry in FLUTTER_VERSIONS.items():
        stamp = flutter_version_stamp(version)
        asserts.equals(env, entry.framework_revision, stamp.framework_revision)
        asserts.equals(env, "stable", stamp.channel)
        asserts.equals(env, "https://github.com/flutter/flutter.git", stamp.git_url)
    asserts.equals(env, None, flutter_version_stamp("0.0.1"), "a custom version has no stamp")
    asserts.equals(env, "", version_stamp_attrs(None), "download mode stamps from the table")
    asserts.equals(
        env,
        '    channel = "beta",\n    framework_revision = "abc",\n',
        version_stamp_attrs(struct(channel = "beta", framework_revision = "abc", git_url = "")),
        "a local SDK's manifest values, each one it has",
    )
    return unittest.end(env)

_version_defines_test = unittest.make(_version_defines_test_impl)
_reserved_keys_test = unittest.make(_reserved_keys_test_impl)
_version_stamp_test = unittest.make(_version_stamp_test_impl)

# -- Analysis tests -----------------------------------------------------------

def _request_argv(actions, action):
    """The request of a module compile: its `argv`, followed by the lines of its `--closure-file`."""
    argv = action.argv
    if "--closure-file" not in argv:
        return argv
    path = argv[argv.index("--closure-file") + 1]
    for a in actions:
        if a.content != None and [f for f in a.outputs.to_list() if f.path == path]:
            return argv + a.content.split("\n")
    fail("no action writes %s" % path)

def _assert_sdk_defines(env, action, what, actions = None):
    """The action carries the SDK's version defines once each, in order, with the toolchain's values."""
    if action == None:
        return
    argv = _request_argv(actions, action) if actions != None else action.argv
    found = [a[len("-D"):] for a in argv if a.startswith("-D") and a[len("-D"):].split("=", 1)[0] in FLUTTER_VERSION_DEFINE_KEYS]
    asserts.equals(env, list(FLUTTER_VERSION_DEFINE_KEYS), [d.split("=", 1)[0] for d in found], "%s carries each SDK define once: %s" % (what, found))
    values = {d.split("=", 1)[0]: d.split("=", 1)[1] for d in found}
    version = values.get("FLUTTER_VERSION", "")
    entry = FLUTTER_VERSIONS.get(version)
    asserts.true(env, entry != None, "%s: FLUTTER_VERSION=%s is the toolchain's listed version" % (what, version))
    if entry == None:
        return
    asserts.equals(env, "stable", values.get("FLUTTER_CHANNEL"))
    asserts.equals(env, "https://github.com/flutter/flutter.git", values.get("FLUTTER_GIT_URL"))
    asserts.equals(env, entry.framework_revision[:10], values.get("FLUTTER_FRAMEWORK_REVISION"))
    asserts.equals(env, entry.engine_revision[:10], values.get("FLUTTER_ENGINE_REVISION"))
    asserts.true(env, values.get("FLUTTER_DART_VERSION", "") != "", "%s names the Dart version" % what)

def _actions(env, mnemonic):
    return [a for a in analysistest.target_actions(env) if a.mnemonic == mnemonic]

def _whole_program_test_impl(ctx):
    """A release app's whole-program compile carries the SDK's defines."""
    env = analysistest.begin(ctx)
    compiles = _actions(env, "FlutterKernelCompile")
    asserts.equals(env, 1, len(compiles), "one FlutterKernelCompile")
    _assert_sdk_defines(env, compiles[0] if compiles else None, "the whole-program compile")
    return analysistest.end(env)

def _modular_test_impl(ctx):
    """A debug program's entry module, and each per-flavour fix-up of its shared modules, carry them."""
    env = analysistest.begin(ctx)
    modules = _actions(env, "DartKernel")
    asserts.true(env, len(modules) > 0, "the program compiles modules")
    fixups = [a for a in modules if "--fixup-of" in a.argv]
    asserts.equals(env, ctx.attr.fixups, len(fixups) > 0, "fix-ups: %s" % ctx.attr.fixups)
    actions = analysistest.target_actions(env)
    for action in modules:
        _assert_sdk_defines(env, action, action.outputs.to_list()[0].short_path, actions = actions)
    return analysistest.end(env)

def _web_test_impl(ctx):
    """Both web compilers carry them."""
    env = analysistest.begin(ctx)
    for mnemonic in ["FlutterDart2Wasm", "FlutterDart2JS"]:
        compiles = _actions(env, mnemonic)
        asserts.equals(env, 1, len(compiles), "one %s" % mnemonic)
        _assert_sdk_defines(env, compiles[0] if compiles else None, mnemonic)
    return analysistest.end(env)

def _refused_test_impl(ctx):
    env = analysistest.begin(ctx)
    for expected in ctx.attr.expected_messages:
        asserts.expect_failure(env, expected)
    return analysistest.end(env)

_whole_program_test = analysistest.make(_whole_program_test_impl, config_settings = _OPT)
_modular_test = analysistest.make(_modular_test_impl, attrs = {"fixups": attr.bool()}, config_settings = _DBG)
_web_dbg_test = analysistest.make(_web_test_impl, config_settings = _DBG)
_web_opt_test = analysistest.make(_web_test_impl, config_settings = _OPT)
_refused_test = analysistest.make(
    _refused_test_impl,
    expect_failure = True,
    attrs = {"expected_messages": attr.string_list(mandatory = True)},
)
_refused_flag_test = analysistest.make(
    _refused_test_impl,
    expect_failure = True,
    attrs = {"expected_messages": attr.string_list(mandatory = True)},
    config_settings = {str(Label("//flutter:extra_dart_defines")): ["FLUTTER_DART_VERSION=1.0.0"]},
)

def sdk_defines_test_suite(name):
    """Declares the fixtures and tests of the SDK's version defines.

    Args:
        name: The test_suite name.
    """
    small_unittest_suite(
        name + "_unit",
        _version_defines_test,
        _reserved_keys_test,
        _version_stamp_test,
    )

    flutter_application(name = name + "_app", **(_APP | {"deps": _DEPS}))
    flutter_application(name = name + "_flavored_app", **(_APP | {"deps": _DEPS, "flavor": "prod"}))
    flutter_test(
        name = name + "_flutter_test",
        package_name = "sdk_defines_flutter_test",
        main = "lib/web_fixture_main.dart",
        deps = ["//flutter/tests/flutter_test_analyze_fixture/fake_test_api"],
        tags = ["manual"],
    )
    flutter_web_bundle(
        name = name + "_web",
        package_name = "web_fixture",
        main = "lib/web_fixture_main.dart",
        js_fallback = "true",
        tags = ["manual"],
    )
    flutter_application(name = name + "_app_refused", **(_APP | {"defines": ["FLUTTER_VERSION=1.0.0"]}))
    flutter_test(
        name = name + "_flutter_test_refused",
        package_name = "sdk_defines_flutter_test",
        main = "lib/web_fixture_main.dart",
        defines = ["FLUTTER_ENGINE_REVISION=abc"],
        deps = ["//flutter/tests/flutter_test_analyze_fixture/fake_test_api"],
        tags = ["manual"],
    )

    _whole_program_test(name = name + "_whole_program", target_under_test = ":" + name + "_app")
    _modular_test(name = name + "_entry", target_under_test = ":" + name + "_app")
    _modular_test(name = name + "_fixups", target_under_test = ":" + name + "_flavored_app", fixups = True)
    _modular_test(name = name + "_test_entry", target_under_test = ":" + name + "_flutter_test")
    _web_dbg_test(name = name + "_web_dbg", target_under_test = ":" + name + "_web")
    _web_opt_test(name = name + "_web_opt", target_under_test = ":" + name + "_web")
    _refused_test(
        name = name + "_app_refused_test",
        target_under_test = ":" + name + "_app_refused",
        expected_messages = ["FLUTTER_VERSION=1.0.0", "is set by the build from the Flutter SDK", "FlutterVersion"],
    )
    _refused_test(
        name = name + "_flutter_test_refused_test",
        target_under_test = ":" + name + "_flutter_test_refused",
        expected_messages = ["FLUTTER_ENGINE_REVISION=abc", "is set by the build from the Flutter SDK"],
    )
    _refused_flag_test(
        name = name + "_flag_refused_test",
        target_under_test = ":" + name + "_app",
        expected_messages = ["FLUTTER_DART_VERSION=1.0.0", "extra_dart_defines", "is set by the build from the Flutter SDK"],
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_whole_program",
            ":" + name + "_entry",
            ":" + name + "_fixups",
            ":" + name + "_test_entry",
            ":" + name + "_web_dbg",
            ":" + name + "_web_opt",
            ":" + name + "_app_refused_test",
            ":" + name + "_flutter_test_refused_test",
            ":" + name + "_flag_refused_test",
        ],
    )
