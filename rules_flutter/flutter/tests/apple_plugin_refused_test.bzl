"""Tests for a plugin whose Apple side cannot be built: only an Apple application that links it fails.

Its side is refused (`flutter_apple_plugin_refused`), or the Mac has no Xcode (`macos_without_xcode`).
"""

load("@apple_support//xcode:xcode_config.bzl", "xcode_config")
load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@rules_apple//apple:apple_static_library.bzl", "apple_static_library")
load("@rules_cc//cc:cc_binary.bzl", "cc_binary")
load("//flutter:defs.bzl", "flutter_plugin")
load("//flutter:ios.bzl", "flutter_apple_plugin_library")
load("//flutter:providers.bzl", "FlutterApplicationInfo", "FlutterInfo")
load("//flutter/private:flutter_apple_plugin_refused.bzl", "apple_plugins_refused_error", "flutter_apple_plugin_refused")
load("//flutter/private:flutter_apple_plugins_aggregator.bzl", "flutter_apple_plugins_aggregator")
load("//flutter/private:flutter_pub_apple.bzl", "apple_plugin_targets", "plugin_apple_libs_arg", "with_apple_resource_libs")
load("//flutter/private:flutter_pub_apple_local.bzl", "unbuildable_apple_content")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _message_test_impl(ctx):
    env = unittest.begin(ctx)
    b = struct(platform = "macos", refused = struct(plugin = "b", message = "b: no"))
    a = struct(platform = "macos", refused = struct(plugin = "a", message = "a: no"))
    plain = struct(platform = "macos", refused = None)
    asserts.equals(env, None, apple_plugins_refused_error([plain], "macos"))
    asserts.equals(env, None, apple_plugins_refused_error([b, a], "ios"), "another platform's refusal")
    asserts.equals(env, "a: no\nb: no", apple_plugins_refused_error([b, plain, a, b], "macos"))
    return unittest.end(env)

_message_test = unittest.make(_message_test_impl)

def _spoke_test_impl(ctx):
    env = unittest.begin(ctx)
    macos = apple_plugin_targets("both", ["macos/Classes"], [], "macos")
    ios = apple_plugin_targets("both", ["ios/Classes"], [], "ios")
    end = "\nexports_files([])\n"
    asserts.equals(env, macos + ios + end, unbuildable_apple_content(macos + ios + end, "both", {}))
    one = unbuildable_apple_content(macos + ios + end, "both", {"macos": "why"})
    asserts.true(env, one.endswith(ios + end), one)
    asserts.equals(env, 1, one.count('flutter_apple_plugin_refused(\n    name = "both_apple_macos",'), one)
    asserts.false(env, "macos/Classes" in one, "the refused library is gone:\n" + one)
    two = unbuildable_apple_content(macos + ios + end, "both", {"ios": "why", "macos": "why"})
    asserts.false(env, "flutter_apple_plugin_library(" in two, two)
    asserts.true(env, two.endswith(end), two)
    for platform in ("ios", "macos"):
        asserts.equals(env, 1, two.count('    platform = "%s",\n    plugin = "both",' % platform), two)
    return unittest.end(env)

_spoke_test = unittest.make(_spoke_test_impl)

def _without_xcode_spoke_test_impl(ctx):
    env = unittest.begin(ctx)
    no_xcode = '"@rules_flutter//flutter/private/settings:macos_without_xcode": [],'
    asserts.equals(env, 1, plugin_apple_libs_arg("p", ["macos/Classes"], ["ios/Classes"]).count(no_xcode))
    asserts.equals(env, 0, plugin_apple_libs_arg("p", [], ["ios/Classes"]).count(no_xcode))
    plugin = 'flutter_plugin(\n    name = "p",\n)\n'
    asserts.equals(env, 1, with_apple_resource_libs(plugin, "p", "macos").count(no_xcode))
    asserts.equals(env, 0, with_apple_resource_libs(plugin, "p", "ios").count(no_xcode))
    return unittest.end(env)

_without_xcode_spoke_test = unittest.make(_without_xcode_spoke_test_impl)

def _fake_app_impl(ctx):
    return [FlutterApplicationInfo(
        aot_strip = False,
        apple_plugin_libraries = ctx.attr.plugin[FlutterInfo].apple_plugin_libraries,
    )]

_fake_app = rule(
    implementation = _fake_app_impl,
    attrs = {"plugin": attr.label(providers = [FlutterInfo])},
)

_MACOS = {
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
    "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
    "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
}

_MACOS_WITHOUT_XCODE = {
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
    "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
    "//command_line_option:xcode_version_config": str(Label("//flutter/tests:apple_plugin_refused_test_no_xcode")),
}

def _app_fails_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "refused_plugin: its macos side cannot be built")
    return analysistest.end(env)

_app_fails_test = analysistest.make(_app_fails_test_impl, config_settings = _MACOS, expect_failure = True)

def _passes_test_impl(ctx):
    env = analysistest.begin(ctx)
    return analysistest.end(env)

_passes_test = analysistest.make(_passes_test_impl, config_settings = _MACOS)

def _libraries_test_impl(ctx):
    env = analysistest.begin(ctx)
    entries = analysistest.target_under_test(env)[FlutterApplicationInfo].apple_plugin_libraries.to_list()
    asserts.equals(env, ctx.attr.expected, [entry.package for entry in entries])
    return analysistest.end(env)

_EXPECTED = {"expected": attr.string_list(doc = "The plugins whose library the application links.")}

_libraries_test = analysistest.make(_libraries_test_impl, attrs = _EXPECTED, config_settings = _MACOS)

_libraries_without_xcode_test = analysistest.make(_libraries_test_impl, attrs = _EXPECTED, config_settings = _MACOS_WITHOUT_XCODE)

def _build_fails_test_impl(ctx):
    env = analysistest.begin(ctx)
    outputs = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    asserts.equals(env, 1, len(outputs), "a build of the stand-in runs an action")
    action = [a for a in analysistest.target_actions(env) if outputs[0] in a.outputs.to_list()][0]
    asserts.true(env, "exit 1" in action.argv[2], action.argv)
    asserts.equals(env, "refused_plugin: its macos side cannot be built", action.argv[-1])
    return analysistest.end(env)

_build_fails_test = analysistest.make(_build_fails_test_impl)

def _takes_the_refusal_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == ctx.attr.mnemonic]
    asserts.true(env, len(actions) > 0, "the target has a %s action" % ctx.attr.mnemonic)
    for action in actions:
        refusals = [f for f in action.inputs.to_list() if f.basename.endswith("_refusal.refused.a")]
        asserts.equals(env, 1, len(refusals), "what names the library itself runs the refusal")
    return analysistest.end(env)

_MNEMONIC = {"mnemonic": attr.string(doc = "The mnemonic of the actions that link or archive the target.")}

_link_takes_the_refusal_test = analysistest.make(_takes_the_refusal_test_impl, attrs = _MNEMONIC)

_archive_takes_the_refusal_test = analysistest.make(_takes_the_refusal_test_impl, attrs = _MNEMONIC, config_settings = _MACOS)

def apple_plugin_refused_test_suite(name):
    """Registers the unit and analysis tests.

    Args:
      name: Name prefix for the generated test targets and suite.
    """
    small_unittest_suite(
        name + "_unit",
        _message_test,
        _spoke_test,
        _without_xcode_spoke_test,
    )
    flutter_apple_plugin_refused(
        name = name + "_refusal",
        message = "refused_plugin: its macos side cannot be built",
        platform = "macos",
        plugin = "refused_plugin",
        tags = ["manual"],
    )
    flutter_plugin(
        name = name + "_plugin",
        apple_libs = select({
            "@platforms//os:macos": [":" + name + "_refusal"],
            "//conditions:default": [],
        }),
        package_name = "refused_plugin",
        platforms = ["linux", "macos"],
        tags = ["manual"],
    )
    _fake_app(
        name = name + "_app",
        plugin = ":" + name + "_plugin",
        tags = ["manual"],
    )
    flutter_apple_plugin_library(
        name = name + "_swift_lib",
        srcs = [],
        module_name = "swift_plugin",
        platform = "macos",
        tags = ["manual"],
    )
    flutter_plugin(
        name = name + "_swift_plugin",
        apple_libs = select({
            "@platforms//os:macos": [":" + name + "_swift_lib"],
            "//flutter/private/settings:macos_without_xcode": [],
            "//conditions:default": [],
        }),
        package_name = "swift_plugin",
        platforms = ["linux", "macos"],
        tags = ["manual"],
    )
    _fake_app(
        name = name + "_swift_app",
        plugin = ":" + name + "_swift_plugin",
        tags = ["manual"],
    )
    xcode_config(
        name = name + "_no_xcode",
        tags = ["manual"],
    )
    _libraries_test(
        name = name + "_xcode_test",
        size = "small",
        expected = ["swift_plugin"],
        target_under_test = ":" + name + "_swift_app",
    )
    _libraries_without_xcode_test(
        name = name + "_without_xcode_test",
        size = "small",
        expected = [],
        target_under_test = ":" + name + "_swift_app",
    )
    tests = [
        ":" + name + "_unit",
        ":" + name + "_xcode_test",
        ":" + name + "_without_xcode_test",
    ]
    for case, test, left_out in (
        ("linked_fails", _app_fails_test, {}),
        ("excluded_passes", _passes_test, {"exclude_plugins": ["refused_plugin"]}),
        ("runner_provided_passes", _passes_test, {"runner_provided_plugins": ["refused_plugin"]}),
    ):
        flutter_apple_plugins_aggregator(
            name = name + "_" + case + "_plugins",
            application = ":" + name + "_app",
            platform = "macos",
            tags = ["manual"],
            **left_out
        )
        test(
            name = name + "_" + case + "_test",
            size = "small",
            target_under_test = ":" + name + "_" + case + "_plugins",
        )
        tests.append(":" + name + "_" + case + "_test")
    _passes_test(
        name = name + "_plugin_alone_passes_test",
        size = "small",
        target_under_test = ":" + name + "_app",
    )
    _build_fails_test(
        name = name + "_build_fails_test",
        size = "small",
        target_under_test = ":" + name + "_refusal",
    )
    cc_binary(
        name = name + "_links_the_refusal",
        tags = ["manual"],
        deps = [":" + name + "_refusal"],
    )
    _link_takes_the_refusal_test(
        name = name + "_link_takes_the_refusal_test",
        size = "small",
        mnemonic = "CppLink",
        target_under_test = ":" + name + "_links_the_refusal",
    )
    apple_static_library(
        name = name + "_archives_the_refusal",
        minimum_os_version = "12.0",
        platform_type = "macos",
        tags = ["manual"],
        deps = [":" + name + "_refusal"],
    )
    _archive_takes_the_refusal_test(
        name = name + "_archive_takes_the_refusal_test",
        size = "small",
        mnemonic = "CppArchive",
        target_under_test = ":" + name + "_archives_the_refusal",
    )
    native.test_suite(
        name = name,
        tests = tests + [
            ":" + name + "_archive_takes_the_refusal_test",
            ":" + name + "_link_takes_the_refusal_test",
            ":" + name + "_build_fails_test",
            ":" + name + "_plugin_alone_passes_test",
        ],
    )
