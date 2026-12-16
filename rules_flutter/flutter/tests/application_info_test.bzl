"""Analysis tests for what `FlutterApplicationInfo` says of a build.

The mode, flavor, package, target and version an application is built with,
read off the provider, and where the version comes from: the flags
`//flutter:build_name` and `//flutter:build_number`, else the application's
attributes, else (in an action) the pubspec. Only application rules read the
flags: a test's bundle does not change with them, so a new CI build number
runs no test again.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//flutter:defs.bzl", "flutter_test")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:flutter_application.bzl", "flutter_application")
load("//flutter/private:flutter_web_application.bzl", "flutter_web_bundle")
load(":action_content.bzl", "written_json")

visibility(["//flutter/tests/..."])

_PACKAGE = "app_info_fixture"
_MAIN = "lib/language_version_main.dart"
_PUBSPEC = "app_version_fixture/pubspec.yaml"

_BUILD_NAME = str(Label("//flutter:build_name"))
_BUILD_NUMBER = str(Label("//flutter:build_number"))
_PROFILE_FLAG = str(Label("//flutter:profile"))

_DBG = {
    "//command_line_option:compilation_mode": "dbg",
    _PROFILE_FLAG: False,
}

_FLAGS = _DBG | {
    _BUILD_NAME: "9.9.9",
    _BUILD_NUMBER: "128",
}

def _info(env):
    return analysistest.target_under_test(env)[FlutterApplicationInfo]

def _actions(env, mnemonic):
    return [a for a in analysistest.target_actions(env) if a.mnemonic == mnemonic]

def _one(env, mnemonic):
    actions = _actions(env, mnemonic)
    asserts.equals(env, 1, len(actions), "expected exactly one %s action" % mnemonic)
    return actions[0] if actions else None

def _flag_value(argv, flag):
    """The value after `flag` in `argv`, or None when it is not there."""
    for i, arg in enumerate(argv):
        if arg == flag and i + 1 < len(argv):
            return argv[i + 1]
    return None

def _assert_tool_version(env, mnemonic, build_name, build_number):
    """The asset tool action `mnemonic` passes this version (None: passes none)."""
    action = _one(env, mnemonic)
    argv = action.argv if action else []
    asserts.equals(env, build_name, _flag_value(argv, "--build-name"), "--build-name of %s" % mnemonic)
    asserts.equals(env, build_number, _flag_value(argv, "--build-number"), "--build-number of %s" % mnemonic)

def _mode_test_impl(ctx):
    """`mode`, and the deprecated `is_debug`, say the build's mode."""
    env = analysistest.begin(ctx)
    info = _info(env)
    asserts.equals(env, ctx.attr.mode, info.mode)
    asserts.equals(env, ctx.attr.mode == "debug", info.is_debug)
    asserts.equals(env, "dev", info.flavor)
    asserts.equals(env, _PACKAGE, info.package_name)
    return analysistest.end(env)

_MODE_ATTRS = {"mode": attr.string(mandatory = True)}

_profile_mode_test = analysistest.make(
    _mode_test_impl,
    attrs = _MODE_ATTRS,
    config_settings = {"//command_line_option:compilation_mode": "opt", _PROFILE_FLAG: True},
)
_release_mode_test = analysistest.make(
    _mode_test_impl,
    attrs = _MODE_ATTRS,
    config_settings = {"//command_line_option:compilation_mode": "opt", _PROFILE_FLAG: False},
)
_debug_mode_test = analysistest.make(_mode_test_impl, attrs = _MODE_ATTRS, config_settings = _DBG)

def _target_test_impl(ctx):
    """`target_os` and `target_cpu` name the target platform as Dart's hooks do."""
    env = analysistest.begin(ctx)
    info = _info(env)
    asserts.equals(env, "android", info.target_os)
    asserts.equals(env, "arm64", info.target_cpu)
    return analysistest.end(env)

_target_test = analysistest.make(
    _target_test_impl,
    config_settings = _DBG | {"//command_line_option:platforms": str(Label("//flutter/platforms:android_arm64"))},
)

def _version_flags_test_impl(ctx):
    """The flags win over the attributes: in the version file, the provider and `version.json`."""
    env = analysistest.begin(ctx)
    info = _info(env)
    asserts.equals(env, {"build_name": "9.9.9", "build_number": "128"}, written_json(env, ".version.json"))
    asserts.equals(env, "9.9.9", info.build_name_override)
    asserts.equals(env, "128", info.build_number_override)
    asserts.equals(env, [], _actions(env, "FlutterAppVersion"), "no action reads the pubspec")
    _assert_tool_version(env, "FlutterAssets", "9.9.9", "128")
    return analysistest.end(env)

_version_flags_test = analysistest.make(_version_flags_test_impl, config_settings = _FLAGS)

def _version_attrs_test_impl(ctx):
    """Without the flags, the attributes say the version."""
    env = analysistest.begin(ctx)
    info = _info(env)
    asserts.equals(env, {"build_name": "2.0.0", "build_number": "7"}, written_json(env, ".version.json"))
    asserts.equals(env, "2.0.0", info.build_name_override)
    asserts.equals(env, "7", info.build_number_override)
    asserts.equals(env, ["_version_attrs_app.version.json"], [f.basename for f in analysistest.target_under_test(env)[OutputGroupInfo].version.to_list()])
    _assert_tool_version(env, "FlutterAssets", "2.0.0", "7")
    return analysistest.end(env)

_version_attrs_test = analysistest.make(_version_attrs_test_impl, config_settings = _DBG)

def _version_pubspec_test_impl(ctx):
    """With neither, an action reads the pubspec's `version` into the version file."""
    env = analysistest.begin(ctx)
    info = _info(env)
    asserts.equals(env, "", info.build_name_override)
    asserts.equals(env, "", info.build_number_override)
    action = _one(env, "FlutterAppVersion")
    if action:
        argv = action.argv
        asserts.true(env, "version" in argv, "the asset tool's version command: %s" % argv)
        asserts.true(env, _flag_value(argv, "--pubspec").endswith("/" + _PUBSPEC), "--pubspec in %s" % argv)
        asserts.equals(env, None, _flag_value(argv, "--build-name"))
        asserts.equals(env, None, _flag_value(argv, "--build-number"))

        # Beside the JSON, the version as Dart defines, which the app's compiles read (build_version_defines_test).
        outputs = action.outputs.to_list()
        asserts.equals(env, info.version_file, outputs[0])
        asserts.equals(env, ["_version_pubspec_app.version.defines"], [f.basename for f in outputs[1:]])
    _assert_tool_version(env, "FlutterAssets", None, None)
    return analysistest.end(env)

_version_pubspec_test = analysistest.make(_version_pubspec_test_impl, config_settings = _DBG)

def _version_partial_test_impl(ctx):
    """A flag that says one value: the action takes it, and reads the other from the pubspec."""
    env = analysistest.begin(ctx)
    info = _info(env)
    asserts.equals(env, "", info.build_name_override)
    asserts.equals(env, "128", info.build_number_override)
    action = _one(env, "FlutterAppVersion")
    if action:
        asserts.equals(env, None, _flag_value(action.argv, "--build-name"))
        asserts.equals(env, "128", _flag_value(action.argv, "--build-number"))
    _assert_tool_version(env, "FlutterAssets", None, "128")
    return analysistest.end(env)

_version_partial_test = analysistest.make(
    _version_partial_test_impl,
    config_settings = _DBG | {_BUILD_NUMBER: "128"},
)

def _web_flags_test_impl(ctx):
    """A web app reads the flags too: its `version.json` has them."""
    env = analysistest.begin(ctx)
    _assert_tool_version(env, "FlutterWebBundle", "9.9.9", "128")
    return analysistest.end(env)

_web_flags_test = analysistest.make(_web_flags_test_impl, config_settings = _FLAGS)

def _test_ignores_flags_test_impl(ctx):
    """A `flutter_test` bundles its own attributes' version whatever the flags say."""
    env = analysistest.begin(ctx)
    _assert_tool_version(env, "FlutterAssets", None, "5")
    return analysistest.end(env)

_test_ignores_flags_test = analysistest.make(_test_ignores_flags_test_impl, config_settings = _FLAGS)

def _code_assets_test_impl(ctx):
    """`bundled_code_assets` is `struct(directory, libraries)` on every platform."""
    env = analysistest.begin(ctx)
    code_assets = _info(env).bundled_code_assets
    asserts.equals(env, "struct", type(code_assets))
    asserts.equals(env, ctx.attr.directory, code_assets.directory != None, "directory: %s" % code_assets.directory)
    asserts.equals(env, not ctx.attr.directory, len(code_assets.libraries) > 0, "libraries: %s" % code_assets.libraries)
    return analysistest.end(env)

_CODE_ASSETS_ATTRS = {"directory": attr.bool(mandatory = True)}

_linux_code_assets_test = analysistest.make(
    _code_assets_test_impl,
    attrs = _CODE_ASSETS_ATTRS,
    config_settings = _DBG | {"//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64"))},
)

# Apple: macOS takes the bundle directory, as Linux does (its build hooks
# run, and `flutter_macos_native_libs` copies the directory's files), and its
# fixture is compatible with it.
_apple_code_assets_test = analysistest.make(
    _code_assets_test_impl,
    attrs = _CODE_ASSETS_ATTRS,
    config_settings = _DBG | {"//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64"))},
)

def application_info_test_suite(name):
    """Instantiates the fixtures and the analysis tests over them.

    The fixtures are `manual` and never built: with no `deps` there is no
    `package:flutter`, so they would not compile. The tests read the provider
    and the actions analysis declares.

    Args:
      name: The test_suite name.
    """
    flutter_application(
        name = "_app_info_app",
        package_name = _PACKAGE,
        main = _MAIN,
        flavor = "dev",
        tags = ["manual"],
    )
    flutter_application(
        name = "_version_attrs_app",
        package_name = _PACKAGE,
        main = _MAIN,
        pubspec = _PUBSPEC,
        build_name = "2.0.0",
        build_number = "7",
        tags = ["manual"],
    )
    flutter_application(
        name = "_version_pubspec_app",
        package_name = _PACKAGE,
        main = _MAIN,
        pubspec = _PUBSPEC,
        tags = ["manual"],
    )
    flutter_web_bundle(
        name = "_version_web_app",
        package_name = "web_fixture",
        main = "lib/web_fixture_main.dart",
        tags = ["manual"],
    )
    flutter_test(
        name = "_version_test_fixture",
        package_name = _PACKAGE,
        main = _MAIN,
        build_number = "5",
        tags = ["manual"],
        deps = ["//flutter/tests/flutter_test_analyze_fixture/fake_test_api"],
    )

    tests = []
    for suffix, rule, target, kwargs in [
        ("profile_mode", _profile_mode_test, "_app_info_app", {"mode": "profile"}),
        ("release_mode", _release_mode_test, "_app_info_app", {"mode": "release"}),
        ("debug_mode", _debug_mode_test, "_app_info_app", {"mode": "debug"}),
        ("target", _target_test, "_app_info_app", {}),
        ("version_flags", _version_flags_test, "_version_attrs_app", {}),
        ("version_attrs", _version_attrs_test, "_version_attrs_app", {}),
        ("version_pubspec", _version_pubspec_test, "_version_pubspec_app", {}),
        ("version_partial", _version_partial_test, "_version_pubspec_app", {}),
        ("web_flags", _web_flags_test, "_version_web_app", {}),
        ("test_ignores_flags", _test_ignores_flags_test, "_version_test_fixture", {}),
        ("linux_code_assets", _linux_code_assets_test, "//flutter/tests/dart_asset_fixture/app:assets_app", {"directory": True}),
    ]:
        rule(
            name = "%s_%s" % (name, suffix),
            target_under_test = target if target.startswith("//") else ":" + target,
            target_compatible_with = HOST_COMPATIBLE,
            **kwargs
        )
        tests.append(":%s_%s" % (name, suffix))

    # An Apple app with a C++ code asset analyses only where an Apple C++
    # toolchain resolves: on macOS.
    _apple_code_assets_test(
        name = name + "_apple_code_assets",
        target_under_test = "//flutter/tests/dart_asset_fixture/app:assets_app",
        directory = True,
        target_compatible_with = ["@platforms//os:macos"],
    )
    tests.append(":%s_apple_code_assets" % name)

    native.test_suite(name = name, tests = tests)
