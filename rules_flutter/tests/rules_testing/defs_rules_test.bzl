"""Direct `rules_testing` analysis tests for `//flutter:defs.bzl` rules."""

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("@rules_testing//lib:util.bzl", "TestingAspectInfo")
load("//flutter:defs.bzl", "flutter_apple_plist_values", "flutter_native_library")
load("//flutter:providers.bzl", "FlutterNativeLibraryInfo")
load(":rule_coverage.bzl", "expect_action", "expect_default_outputs", "expect_no_actions")

visibility(["//tests/..."])

def _flutter_native_library_analysis_test_impl(env, target):
    env.expect.that_target(target).has_provider(FlutterNativeLibraryInfo)
    expect_default_outputs(env, target, ["libasset_fixture.so"])
    expect_no_actions(env, target)

def _flutter_native_library_analysis_test(name):
    flutter_native_library(
        name = name + "_subject",
        library = "//flutter/tests/dart_asset_fixture:asset_fixture_shared",
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _flutter_native_library_analysis_test_impl,
        target = name + "_subject",
        # The library file is named for the target platform (.so on Linux,
        # .dylib on macOS), so the case is analysed for Linux on every host.
        config_settings = {
            "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        },
    )

def _flutter_apple_plist_values_analysis_test_impl(env, target):
    expect_default_outputs(env, target, ["Info.plist"])
    action = expect_action(
        env,
        target,
        "FlutterApplePlistValues",
        args = [
            "--var",
            "DISPLAY_NAME=Widget",
        ],
        inputs = [
            "Info.plist",
            "secret_key.txt",
        ],
        output = "Info.plist",
    )
    action.argv().contains_predicate(matching.str_endswith("secret_key.txt"))
    plist_actions = [a for a in target[TestingAspectInfo].actions if a.mnemonic == "FlutterApplePlistValues"]
    for arg in plist_actions[0].argv:
        env.expect.that_bool("DO_NOT_LEAK_ON_ARGV" in arg).equals(False)

def _flutter_apple_plist_values_analysis_test(name):
    write_file(
        name = name + "_plist",
        out = name + "_dir/Info.plist",
        content = ["<plist><dict><key>K</key><string>$(DISPLAY_NAME)$(API_KEY)</string></dict></plist>"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_secret",
        out = name + "_dir/secret_key.txt",
        content = ["DO_NOT_LEAK_ON_ARGV"],
        tags = ["manual"],
    )
    flutter_apple_plist_values(
        name = name + "_subject",
        src = ":" + name + "_plist",
        value_files = {"API_KEY": ":" + name + "_secret"},
        values = {"DISPLAY_NAME": "Widget"},
        tags = ["manual"],
    )
    analysis_test(
        name = name,
        impl = _flutter_apple_plist_values_analysis_test_impl,
        target = name + "_subject",
    )

def defs_rules_test_suite(name):
    """Direct analysis tests for `//flutter:defs.bzl` rules.

    Args:
        name: The test suite name.
    """
    test_suite(
        name = name,
        tests = [
            _flutter_native_library_analysis_test,
            _flutter_apple_plist_values_analysis_test,
        ],
    )
