"""Analysis tests for an app whose plugins come from a pinned model: its configuration, and a stale model."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:flutter_ios_application.bzl", "flutter_ios_model_application", "left_out_warning")

visibility(["//flutter/private/apple_model/..."])

def _fake_application_impl(ctx):
    plugins = [
        struct(name = name, platforms = {"ios": {"pluginClass": "Plugin"}})
        for name in ctx.attr.ios_plugins
    ] + [
        # Not for iOS, or with no native class there: the model need not know them.
        struct(name = "android_only", platforms = {"android": {"pluginClass": "Plugin"}}),
        struct(name = "dart_only", platforms = {"ios": {"dartPluginClass": "Plugin", "pluginClass": "none"}}),
        # What the configuration is, for the test to read.
        struct(name = "plugins_from_model=%s" % ctx.attr._plugins_from_model[BuildSettingInfo].value, platforms = {}),
    ]
    return [FlutterApplicationInfo(aot_strip = False, plugins = plugins)]

fake_application = rule(
    doc = "Stands for a flutter_application with the named iOS plugins.",
    implementation = _fake_application_impl,
    attrs = {
        "ios_plugins": attr.string_list(doc = "Plugins with a native iOS class."),
        "_plugins_from_model": attr.label(default = "//flutter/private/settings:plugins_from_model"),
    },
)

def _passes_test_impl(ctx):
    env = analysistest.begin(ctx)
    plugins = [p.name for p in analysistest.target_under_test(env)[FlutterApplicationInfo].plugins]

    # The application is passed on, built where plugin packages bring no Apple library of their own.
    asserts.true(env, "plugins_from_model=True" in plugins, "the application is not in the model's configuration: %s" % plugins)
    asserts.true(env, "url_launcher_ios" in plugins)
    return analysistest.end(env)

_passes_test = analysistest.make(_passes_test_impl)

def _stale_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "the pinned model //:apple_model.json is stale: the app's iOS plugin image_picker_ios is not in it")
    asserts.expect_failure(env, "Pin again: `bazel run //:apple_pin`.")
    return analysistest.end(env)

_stale_test = analysistest.make(_stale_test_impl, expect_failure = True)

def _without_pod_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "no pod in the pinned model //:apple_model.json: image_picker_ios.")

    # The app may have its first plugin with a `Package.swift`: the way there, the way back, and the plugin of neither.
    asserts.expect_failure(env, "give `swiftpm_model` to `flutter.pub` and to `apple_model.pin`, and run `bazel run //:swiftpm_pin`")
    asserts.expect_failure(env, "enable-swift-package-manager: false")
    asserts.expect_failure(env, "belongs in `exclude_plugins`")
    return analysistest.end(env)

_without_pod_test = analysistest.make(_without_pod_test_impl, expect_failure = True)

def _in_neither_model_test_impl(ctx):
    """An app that has both models: the plugin left the pods, and the SwiftPM pin did not run yet."""
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "in neither model: image_picker_ios.")

    # Nothing after the command: no advice to leave the plugin out.
    asserts.expect_failure(env, "Next, on a Mac: `bazel run //app:swiftpm_pin`. (https://")
    return analysistest.end(env)

_in_neither_model_test = analysistest.make(_in_neither_model_test_impl, expect_failure = True)

def _left_out_test_impl(ctx):
    env = unittest.begin(ctx)
    text = left_out_warning("//:app", ["image_picker_ios"], "//:swiftpm_pin")
    asserts.true(env, "`exclude_plugins` leaves out image_picker_ios, and no pinned model has it" in text, text)
    asserts.true(env, "take it out of `exclude_plugins` and run `bazel run //:swiftpm_pin` on a Mac" in text, text)
    text = left_out_warning("//:app", ["image_picker_ios"], "")
    asserts.true(env, "take it out of `exclude_plugins` and pin the app's Swift packages" in text, text)
    return unittest.end(env)

_left_out_test = unittest.make(_left_out_test_impl)

def model_application_test_suite(name):
    """Declares the fixtures and the tests of `flutter_ios_model_application`.

    Args:
        name: The suite's name, and the prefix of its targets.
    """
    fake_application(name = name + "_app", ios_plugins = ["image_picker_ios", "url_launcher_ios"], tags = ["manual"])
    fixtures = {
        "excluded": (_passes_test, dict(plugins = ["url_launcher_ios"], exclude_plugins = ["image_picker_ios"])),
        "known": (_passes_test, dict(plugins = ["image_picker_ios", "url_launcher_ios", "one_more"])),
        "in_neither_model": (_in_neither_model_test, dict(plugins = ["url_launcher_ios"], plugins_without_pod = ["image_picker_ios"], swiftpm_pin = "//app:swiftpm_pin")),
        "stale": (_stale_test, dict(plugins = ["url_launcher_ios"])),
        "without_pod": (_without_pod_test, dict(plugins = ["url_launcher_ios"], plugins_without_pod = ["image_picker_ios"])),
    }
    for fixture, (test, attrs) in fixtures.items():
        flutter_ios_model_application(
            name = "%s_%s_fixture" % (name, fixture),
            application = ":%s_app" % name,
            model = "//:apple_model.json",
            pin_command = "Pin again: `bazel run //:apple_pin`.",
            tags = ["manual"],
            **attrs
        )
        test(
            name = "%s_%s" % (name, fixture),
            size = "small",
            target_under_test = ":%s_%s_fixture" % (name, fixture),
        )
    _left_out_test(name = name + "_left_out", size = "small")
    native.test_suite(name = name, tests = [":%s_%s" % (name, fixture) for fixture in fixtures] + [":%s_left_out" % name])
