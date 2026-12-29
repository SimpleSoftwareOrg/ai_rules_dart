"""A plugin reached only through plain `dart_library` targets is still the application's.

`dart_library` carries no `FlutterInfo`, and a pub package with no plugin
block is one. The fixtures put a Dart plugin with a macOS library one and two
plain Dart libraries below an application, and below a `flutter_library`:

- the application lists the plugin in `FlutterApplicationInfo.plugins`, and
  carries its macOS library on `apple_plugin_libraries`;
- the plugin is direct when the application's own Dart library depends on it,
  as through a `flutter_library`, and not two libraries down or through a pub
  package;
- the generated Dart registrant calls the plugin's `registerWith()`, on the
  host and on Android;
- the `flutter_library` over the Dart libraries carries the plugin on its own
  `FlutterInfo`, and does not count it near.

The application is tested as a plain build makes it, a debug one that compiles
modules, and as a release, which compiles its whole program.

And an application that depends on the plugin as a merged pub cycle's member
names it: the member's target declares its member's plugin as its own.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//flutter:providers.bzl", "FlutterApplicationInfo", "FlutterInfo")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:flutter_application.bzl", "flutter_application")
load(":aot_kernel_inspect.bzl", "AotKernelInspectInfo", "aot_kernel_inspect_aspect")

visibility(["//flutter/tests/..."])

_PLUGIN = "plugin_hop_plugin"
_REGISTER = "PluginHopPlugin.registerWith();"
_MACOS_LIB = "//flutter/tests/plugin_hop_fixture/plugin:plugin_macos"

def _cc_info_stub_impl(_ctx):
    return [CcInfo()]

cc_info_stub = rule(
    implementation = _cc_info_stub_impl,
    doc = "An empty `CcInfo`: a plugin's native library, for analysis only.",
)

def _registrant_content(env):
    target = analysistest.target_under_test(env)
    actions = list(analysistest.target_actions(env))
    if AotKernelInspectInfo in target:
        actions.extend(target[AotKernelInspectInfo].kernel_actions)
    writes = [
        a
        for a in actions
        if a.mnemonic == "FileWrite" and a.outputs.to_list()[0].basename.endswith("plugin_registrant.dart")
    ]
    asserts.equals(env, 1, len(writes), "expected one written plugin registrant")
    return writes[0].content if writes else ""

def _app_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[FlutterApplicationInfo]
    plugins = {p.name: p for p in info.plugins}
    asserts.true(env, _PLUGIN in plugins, "the plugin below the Dart libraries is not the application's: %s" % sorted(plugins))
    if _PLUGIN in plugins:
        asserts.equals(
            env,
            ctx.attr.direct,
            plugins[_PLUGIN].direct,
            "whether the application names the plugin",
        )
    labels = [lib.label for lib in info.apple_plugin_libraries.to_list()]
    asserts.true(
        env,
        Label(_MACOS_LIB) in labels,
        "the plugin's macOS library is not linked: %s" % labels,
    )
    content = _registrant_content(env)
    asserts.true(env, _REGISTER in content, "the registrant does not register the plugin:\n%s" % content)
    return analysistest.end(env)

def _android_registrant_impl(ctx):
    env = analysistest.begin(ctx)
    content = _registrant_content(env)
    asserts.true(env, _REGISTER in content, "the Android registrant does not register the plugin:\n%s" % content)
    return analysistest.end(env)

def _library_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[FlutterInfo]
    names = [e.name for e in info.plugins.to_list()]
    asserts.true(env, _PLUGIN in names, "the library does not carry the plugin below it: %s" % names)
    asserts.equals(env, (), info.own_plugins)
    asserts.equals(env, (), info.near_plugins, "a plugin behind a Dart library is not near")
    asserts.equals(
        env,
        [Label(_MACOS_LIB)],
        [lib.label for lib in info.apple_plugin_libraries.to_list()],
    )
    return analysistest.end(env)

_RELEASE = {str(Label("//flutter:fastbuild_mode")): "release"}
_ANDROID = {"//command_line_option:platforms": str(Label("//flutter/platforms:android_arm64"))}
_APP_ATTRS = {"direct": attr.bool(doc = "Whether the application names the plugin.")}

_app_test = analysistest.make(_app_impl, attrs = _APP_ATTRS)
_app_release_test = analysistest.make(_app_impl, attrs = _APP_ATTRS, config_settings = _RELEASE)
_android_registrant_test = analysistest.make(
    _android_registrant_impl,
    config_settings = _ANDROID,
    extra_target_under_test_aspects = [aot_kernel_inspect_aspect],
)
_android_registrant_release_test = analysistest.make(
    _android_registrant_impl,
    config_settings = _RELEASE | _ANDROID,
    extra_target_under_test_aspects = [aot_kernel_inspect_aspect],
)
_library_test = analysistest.make(_library_impl)

def plugin_hop_test_suite(name):
    """Defines the tests of plugins reached through plain Dart libraries.

    Args:
        name: The test suite name.
    """

    # The application's dependency, and whether the plugin below it is one the
    # application names.
    cases = {
        "one": ("//flutter/tests/plugin_hop_fixture/wrapper", True),
        "pub": ("//flutter/tests/plugin_hop_fixture/pub_wrapper", False),
        "two": ("//flutter/tests/plugin_hop_fixture/outer", False),
        "library": ("//flutter/tests/plugin_hop_fixture/library", False),
        "cycle": ("//flutter/tests/plugin_hop_fixture/cycle", True),
    }
    for case, (dep, _) in cases.items():
        flutter_application(
            name = "_plugin_hop_app_" + case,
            package_name = "plugin_hop_app",
            main = "lib/language_version_main.dart",
            tags = ["manual"],
            deps = [dep],
        )
    tests = []
    for mode, app_test, android_registrant_test in [
        ("", _app_test, _android_registrant_test),
        ("_release", _app_release_test, _android_registrant_release_test),
    ]:
        for case, (_, direct) in cases.items():
            app_test(
                name = name + "_app_" + case + mode,
                target_under_test = ":_plugin_hop_app_" + case,
                direct = direct,
                target_compatible_with = HOST_COMPATIBLE,
            )
            tests.append(":" + name + "_app_" + case + mode)
        android_registrant_test(
            name = name + "_android_registrant" + mode,
            target_under_test = ":_plugin_hop_app_two",
            target_compatible_with = HOST_COMPATIBLE,
        )
        tests.append(":" + name + "_android_registrant" + mode)
    _library_test(
        name = name + "_library",
        target_under_test = "//flutter/tests/plugin_hop_fixture/library",
    )
    native.test_suite(
        name = name,
        tests = tests + [":" + name + "_library"],
    )
