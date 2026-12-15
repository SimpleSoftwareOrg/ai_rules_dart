"""Unit tests for plugin_registrant.bzl pure functions."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//flutter/private:plugin_registrant.bzl",
    "collect_native_registrant_plugins",
    "filter_excluded_native_plugins",
    "make_android_registrant_content",
    "make_ios_objc_header_content",
    "make_ios_objc_impl_content",
    "make_ios_registrant_content",
    "make_linux_registrant_content",
    "make_registrant_content",
    "make_windows_registrant_content",
    "native_registrant_symbol",
)
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _no_plugins_returns_empty_test_impl(ctx):
    env = unittest.begin(ctx)
    result = make_registrant_content([])
    asserts.equals(env, "", result)
    return unittest.end(env)

def _native_only_plugin_returns_empty_test_impl(ctx):
    """Plugins with only pluginClass (no dartPluginClass) produce no registrant."""
    env = unittest.begin(ctx)
    plugins = [struct(
        name = "my_plugin",
        platforms = {"linux": {"pluginClass": "MyPlugin"}},
    )]
    result = make_registrant_content(plugins)
    asserts.equals(env, "", result)
    return unittest.end(env)

def _single_dart_plugin_test_impl(ctx):
    """Non-web registrant is the engine-invocable _PluginRegistrant class.

    The engine looks up `_PluginRegistrant` by name in the library named by
    -Dflutter.dart_plugin_registrant and calls its static `register()` before
    main() on every root-isolate launch (including hot restart), so both the
    class and the method must carry @pragma('vm:entry-point') to survive
    AOT tree-shaking and be lookup-able.
    """
    env = unittest.begin(ctx)
    plugins = [struct(
        name = "url_launcher_web",
        platforms = {"web": {"dartPluginClass": "UrlLauncherPlugin"}},
    )]
    result = make_registrant_content(plugins)
    asserts.true(env, "import 'package:url_launcher_web/url_launcher_web.dart';" in result)
    asserts.true(env, "UrlLauncherPlugin.registerWith();" in result)
    asserts.true(env, "@pragma('vm:entry-point')" in result)
    asserts.true(env, "class _PluginRegistrant {" in result)
    asserts.true(env, "static void register() {" in result)
    return unittest.end(env)

def _multiple_dart_plugins_test_impl(ctx):
    env = unittest.begin(ctx)
    plugins = [
        struct(
            name = "url_launcher_web",
            platforms = {"web": {"dartPluginClass": "UrlLauncherPlugin"}},
        ),
        struct(
            name = "shared_preferences_web",
            platforms = {"web": {"dartPluginClass": "SharedPreferencesPlugin"}},
        ),
    ]
    result = make_registrant_content(plugins)
    asserts.true(env, "UrlLauncherPlugin.registerWith();" in result)
    asserts.true(env, "SharedPreferencesPlugin.registerWith();" in result)
    return unittest.end(env)

def _mixed_native_and_dart_plugins_test_impl(ctx):
    """Only plugins with dartPluginClass appear in registrant."""
    env = unittest.begin(ctx)
    plugins = [
        struct(
            name = "url_launcher_linux",
            platforms = {"linux": {"pluginClass": "UrlLauncherLinux"}},
        ),
        struct(
            name = "url_launcher_web",
            platforms = {"web": {"dartPluginClass": "UrlLauncherPlugin"}},
        ),
    ]
    result = make_registrant_content(plugins)
    asserts.true(env, "UrlLauncherPlugin.registerWith();" in result)
    asserts.true(env, "url_launcher_linux" not in result)
    return unittest.end(env)

def _multi_platform_plugin_registers_once_test_impl(ctx):
    """A plugin with dartPluginClass on multiple platforms registers only once."""
    env = unittest.begin(ctx)
    plugins = [struct(
        name = "my_plugin",
        platforms = {
            "web": {"dartPluginClass": "MyPlugin"},
            "linux": {"dartPluginClass": "MyPlugin"},
        },
    )]
    result = make_registrant_content(plugins)

    # Should have exactly one registerWith call.
    asserts.equals(env, 1, result.count("MyPlugin.registerWith();"))
    return unittest.end(env)

def _dart_file_name_override_test_impl(ctx):
    """dartFileName in platform info overrides the default import filename."""
    env = unittest.begin(ctx)
    plugins = [struct(
        name = "my_plugin",
        platforms = {"web": {"dartPluginClass": "MyPlugin", "dartFileName": "custom_file.dart"}},
    )]
    result = make_registrant_content(plugins)
    asserts.true(env, "import 'package:my_plugin/custom_file.dart';" in result)
    asserts.true(env, "MyPlugin.registerWith();" in result)
    return unittest.end(env)

def _platform_filters_web_only_test_impl(ctx):
    """With target_platform='web', only web dartPluginClass plugins are registered."""
    env = unittest.begin(ctx)
    plugins = [
        struct(
            name = "url_launcher",
            platforms = {
                "web": {"dartPluginClass": "UrlLauncherWeb"},
                "android": {"dartPluginClass": "UrlLauncherAndroid"},
            },
        ),
        struct(
            name = "camera",
            platforms = {
                "android": {"dartPluginClass": "CameraAndroid"},
            },
        ),
    ]
    result = make_registrant_content(plugins, target_platform = "web")
    asserts.true(env, "UrlLauncherWeb.registerWith();" in result)
    asserts.true(env, "UrlLauncherAndroid" not in result)
    asserts.true(env, "CameraAndroid" not in result)
    asserts.true(env, "camera" not in result)
    return unittest.end(env)

def _platform_filters_android_only_test_impl(ctx):
    """With target_platform='android', only android dartPluginClass plugins are registered."""
    env = unittest.begin(ctx)
    plugins = [
        struct(
            name = "url_launcher",
            platforms = {
                "web": {"dartPluginClass": "UrlLauncherWeb"},
                "android": {"dartPluginClass": "UrlLauncherAndroid"},
            },
        ),
        struct(
            name = "camera",
            platforms = {
                "android": {"dartPluginClass": "CameraAndroid"},
            },
        ),
    ]
    result = make_registrant_content(plugins, target_platform = "android")
    asserts.true(env, "UrlLauncherAndroid.registerWith();" in result)
    asserts.true(env, "CameraAndroid.registerWith();" in result)
    asserts.true(env, "UrlLauncherWeb" not in result)
    return unittest.end(env)

def _platform_no_match_returns_empty_test_impl(ctx):
    """When no plugins match the target platform, returns empty."""
    env = unittest.begin(ctx)
    plugins = [
        struct(
            name = "camera",
            platforms = {
                "android": {"dartPluginClass": "CameraAndroid"},
            },
        ),
    ]
    result = make_registrant_content(plugins, target_platform = "web")
    asserts.equals(env, "", result)
    return unittest.end(env)

def _plugins_without_agent_test_impl(ctx):
    """A registrant registers its plugins and nothing else."""
    env = unittest.begin(ctx)
    plugins = [struct(
        name = "my_plugin",
        platforms = {"macos": {"dartPluginClass": "MyPlugin"}},
    )]
    result = make_registrant_content(plugins, target_platform = "macos")
    asserts.true(env, "agent" not in result)
    asserts.true(env, "MyPlugin.registerWith();" in result)
    return unittest.end(env)

def _web_registrant_keeps_function_shape_test_impl(ctx):
    """Web keeps `flutter build web`'s registrant: a `registerPlugins` function.

    It is called by the web bootstrap wrapper, not the engine hook. As the
    Flutter tool writes it, the plugins come sorted by package name, each
    registers with the registrar, and the registrar is installed as the
    platform message handler last, without which no method channel reaches
    a web plugin.
    """
    env = unittest.begin(ctx)
    plugins = [
        struct(name = "url_launcher_web", platforms = {"web": {"pluginClass": "UrlLauncherPlugin"}}),
        struct(name = "camera_web", platforms = {"web": {"pluginClass": "CameraPlugin"}}),
    ]
    result = make_registrant_content(plugins, target_platform = "web")
    asserts.true(env, "void registerPlugins([final Registrar? pluginRegistrar]) {" in result, result)
    asserts.true(env, "_PluginRegistrant" not in result)
    camera = result.find("  CameraPlugin.registerWith(registrar);")
    launcher = result.find("  UrlLauncherPlugin.registerWith(registrar);")
    handler = result.find("  registrar.registerMessageHandler();")
    asserts.true(env, camera != -1 and camera < launcher and launcher < handler, result)
    asserts.true(env, result.find("import 'package:camera_web/") < result.find("import 'package:url_launcher_web/"), result)
    return unittest.end(env)

_t0_test = unittest.make(_no_plugins_returns_empty_test_impl)
_t1_test = unittest.make(_native_only_plugin_returns_empty_test_impl)
_t2_test = unittest.make(_single_dart_plugin_test_impl)
_t3_test = unittest.make(_multiple_dart_plugins_test_impl)
_t4_test = unittest.make(_mixed_native_and_dart_plugins_test_impl)
_t5_test = unittest.make(_multi_platform_plugin_registers_once_test_impl)
_t6_test = unittest.make(_dart_file_name_override_test_impl)
_t8_test = unittest.make(_platform_filters_web_only_test_impl)
_t9_test = unittest.make(_platform_filters_android_only_test_impl)
_t10_test = unittest.make(_platform_no_match_returns_empty_test_impl)
_t12_test = unittest.make(_plugins_without_agent_test_impl)
_t13_test = unittest.make(_web_registrant_keeps_function_shape_test_impl)

def _android_registrant_names_the_declared_package_test_impl(ctx):
    """The registrant constructs `<package>.<pluginClass>`, as flutter_tools does."""
    env = unittest.begin(ctx)
    content = make_android_registrant_content([
        struct(name = "glass_plugin", plugin_class = "GlassPlugin", package = "com.example.glass_plugin"),
    ])
    asserts.true(
        env,
        "flutterEngine.getPlugins().add(new com.example.glass_plugin.GlassPlugin());" in content,
        content,
    )
    return unittest.end(env)

_t15_test = unittest.make(_android_registrant_names_the_declared_package_test_impl)

def _android_registrant_federated_chosen_implementation_test_impl(ctx):
    """The generated Android registrant for a chosen implementation names its class and not the default's."""
    env = unittest.begin(ctx)
    umbrella = struct(
        name = "greeting",
        platforms = {"android": {"default_package": "greeting_android"}},
        implements = "",
    )
    default_impl = struct(
        name = "greeting_android",
        platforms = {
            "android": {
                "package": "com.example.greeting.android",
                "pluginClass": "GreetingAndroidPlugin",
            },
        },
        implements = "greeting",
    )
    chosen_impl = struct(
        name = "greeting_alt",
        platforms = {
            "android": {
                "package": "com.example.greeting.alt",
                "pluginClass": "GreetingAltPlugin",
            },
        },
        implements = "greeting",
        direct = True,
    )
    content = make_android_registrant_content([umbrella, default_impl, chosen_impl])
    asserts.true(
        env,
        "flutterEngine.getPlugins().add(new com.example.greeting.alt.GreetingAltPlugin());" in content,
        content,
    )
    asserts.false(
        env,
        "GreetingAndroidPlugin" in content,
        content,
    )
    return unittest.end(env)

# -- iOS registrants (Swift and ObjC) ------------------------------------------
#
# These assert structure (imports, registration calls, exclusions). That the
# ObjC bytes equal the flutter tool's own
# `_objcPluginRegistryHeaderTemplate` /
# `_objcPluginRegistryImplementationTemplate` from
# `packages/flutter_tools/lib/src/flutter_plugins.dart` is guarded by the
# `objc_drift_test` suite, which renders those templates with the tool's
# mustache semantics and compares against the rule's output.

_IOS_GOLDEN_PLUGINS = [
    struct(name = "path_provider_foundation", plugin_class = "PathProviderPlugin"),
    struct(name = "url_launcher_ios", plugin_class = "URLLauncherPlugin"),
]

def _ios_swift_empty_test_impl(ctx):
    """An app with no iOS plugins still gets a registrant with no imports."""
    env = unittest.begin(ctx)
    result = make_ios_registrant_content([])
    asserts.true(env, "import Flutter" in result, result)
    asserts.true(env, "class GeneratedPluginRegistrant" in result, result)
    asserts.true(env, "register(with:" not in result, result)
    return unittest.end(env)

def _ios_swift_several_plugins_test_impl(ctx):
    """Every plugin gets an import and a registration call."""
    env = unittest.begin(ctx)
    result = make_ios_registrant_content(_IOS_GOLDEN_PLUGINS)
    for p in _IOS_GOLDEN_PLUGINS:
        asserts.true(env, "import %s" % p.name in result, result)
        asserts.true(
            env,
            '%s.register(with: registry.registrar(forPlugin: "%s")!)' % (p.plugin_class, p.plugin_class) in result,
            result,
        )
    return unittest.end(env)

def _ios_swift_exclusion_test_impl(ctx):
    """An excluded plugin gets no import and no registration call."""
    env = unittest.begin(ctx)
    remaining = filter_excluded_native_plugins(_IOS_GOLDEN_PLUGINS, ["url_launcher_ios"], "ios")
    asserts.equals(env, 1, len(remaining))
    result = make_ios_registrant_content(remaining)
    asserts.true(env, "url_launcher_ios" not in result, result)
    asserts.true(env, "URLLauncherPlugin" not in result, result)
    asserts.true(env, "import path_provider_foundation" in result, result)
    asserts.true(env, "PathProviderPlugin.register(with:" in result, result)
    return unittest.end(env)

def _ios_objc_header_test_impl(ctx):
    """The ObjC header declares the registry entry point (it names no plugin)."""
    env = unittest.begin(ctx)
    result = make_ios_objc_header_content()
    asserts.true(env, result.startswith("//\n//  Generated file. Do not edit."), result)
    asserts.true(env, "#import <Flutter/Flutter.h>" in result, result)
    asserts.true(
        env,
        "+ (void)registerWithRegistry:(NSObject<FlutterPluginRegistry>*)registry;" in result,
        result,
    )
    return unittest.end(env)

def _ios_objc_empty_impl_test_impl(ctx):
    """An app with no iOS plugins gets an empty ObjC registrant."""
    env = unittest.begin(ctx)
    result = make_ios_objc_impl_content([])
    asserts.true(env, result.startswith("//\n//  Generated file. Do not edit."), result)
    asserts.true(env, '#import "GeneratedPluginRegistrant.h"' in result, result)
    asserts.true(env, "@implementation GeneratedPluginRegistrant" in result, result)
    asserts.true(env, "registerWithRegistrar" not in result, result)
    return unittest.end(env)

def _ios_objc_two_plugin_impl_test_impl(ctx):
    """Every plugin gets an import fallback and a registration call."""
    env = unittest.begin(ctx)
    result = make_ios_objc_impl_content(_IOS_GOLDEN_PLUGINS)
    for p in _IOS_GOLDEN_PLUGINS:
        asserts.true(
            env,
            "#if __has_include(<%s/%s.h>)" % (p.name, p.plugin_class) in result,
            result,
        )
        asserts.true(env, "@import %s;" % p.name in result, result)
        asserts.true(
            env,
            '[%s registerWithRegistrar:[registry registrarForPlugin:@"%s"]];' % (p.plugin_class, p.plugin_class) in result,
            result,
        )
    return unittest.end(env)

def _ios_objc_exclusion_test_impl(ctx):
    """An excluded plugin gets no import and no registration call in ObjC."""
    env = unittest.begin(ctx)
    remaining = filter_excluded_native_plugins(_IOS_GOLDEN_PLUGINS, ["url_launcher_ios"], "ios")
    result = make_ios_objc_impl_content(remaining)
    asserts.true(env, "url_launcher_ios" not in result, result)
    asserts.true(env, "URLLauncherPlugin" not in result, result)
    asserts.true(
        env,
        "#if __has_include(<path_provider_foundation/PathProviderPlugin.h>)" in result,
        result,
    )
    asserts.true(
        env,
        '[PathProviderPlugin registerWithRegistrar:[registry registrarForPlugin:@"PathProviderPlugin"]];' in result,
        result,
    )
    return unittest.end(env)

_t16_test = unittest.make(_ios_swift_empty_test_impl)
_t17_test = unittest.make(_ios_swift_several_plugins_test_impl)
_t18_test = unittest.make(_ios_swift_exclusion_test_impl)
_t19_test = unittest.make(_ios_objc_header_test_impl)
_t20_test = unittest.make(_ios_objc_empty_impl_test_impl)
_t21_test = unittest.make(_ios_objc_two_plugin_impl_test_impl)
_t22_test = unittest.make(_ios_objc_exclusion_test_impl)
_t23_test = unittest.make(_android_registrant_federated_chosen_implementation_test_impl)

def _desktop_registrants_sorted_and_skip_ffi_test_impl(ctx):
    """Linux and Windows registrants sort by package name and omit FFI-only plugins."""
    env = unittest.begin(ctx)
    plugins = [
        struct(name = "zeta_plugin", platforms = {
            "linux": {"pluginClass": "ZetaLinuxPlugin"},
            "windows": {"pluginClass": "ZetaWindowsPlugin"},
        }),
        struct(name = "ffi_only_plugin", platforms = {
            "linux": {"ffiPlugin": True},
            "windows": {"ffiPlugin": True},
        }),
        struct(name = "none_class_plugin", platforms = {
            "linux": {"pluginClass": "none", "dartPluginClass": "DartOnly"},
            "windows": {"pluginClass": "none", "dartPluginClass": "DartOnly"},
        }),
        struct(name = "alpha_plugin", platforms = {
            "linux": {"pluginClass": "AlphaLinuxPlugin", "ffiPlugin": True},
            "windows": {"pluginClass": "AlphaWindowsPlugin", "ffiPlugin": True},
        }),
    ]

    linux_collected = collect_native_registrant_plugins(plugins, "linux")
    asserts.equals(env, ["alpha_plugin", "zeta_plugin"], [p.name for p in linux_collected])
    linux_cc = make_linux_registrant_content(plugins)
    asserts.true(env, "ffi_only_plugin" not in linux_cc, linux_cc)
    asserts.true(env, "none_class_plugin" not in linux_cc, linux_cc)
    alpha_linux_idx = linux_cc.find("alpha_linux_plugin_register_with_registrar(")
    zeta_linux_idx = linux_cc.find("zeta_linux_plugin_register_with_registrar(")
    asserts.true(env, alpha_linux_idx != -1 and zeta_linux_idx != -1 and alpha_linux_idx < zeta_linux_idx, linux_cc)

    windows_collected = collect_native_registrant_plugins(plugins, "windows")
    asserts.equals(env, ["alpha_plugin", "zeta_plugin"], [p.name for p in windows_collected])
    windows_cc = make_windows_registrant_content(plugins)
    asserts.true(env, "ffi_only_plugin" not in windows_cc, windows_cc)
    asserts.true(env, "none_class_plugin" not in windows_cc, windows_cc)
    alpha_win_idx = windows_cc.find("AlphaWindowsPluginRegisterWithRegistrar(")
    zeta_win_idx = windows_cc.find("ZetaWindowsPluginRegisterWithRegistrar(")
    asserts.true(env, alpha_win_idx != -1 and zeta_win_idx != -1 and alpha_win_idx < zeta_win_idx, windows_cc)

    asserts.equals(env, "url_launcher_plugin_register_with_registrar", native_registrant_symbol("UrlLauncherPlugin", "linux"))
    asserts.equals(env, "UrlLauncherWindowsRegisterWithRegistrar", native_registrant_symbol("UrlLauncherWindows", "windows"))
    return unittest.end(env)

def _desktop_registrants_empty_and_federated_test_impl(ctx):
    """Desktop registrants resolve federated implementations and ignore non-native plugins."""
    env = unittest.begin(ctx)
    umbrella = struct(
        name = "greeting",
        platforms = {"linux": {"default_package": "greeting_linux"}, "windows": {"default_package": "greeting_windows"}},
        implements = "",
    )
    default_linux = struct(
        name = "greeting_linux",
        platforms = {"linux": {"pluginClass": "GreetingLinuxPlugin"}},
        implements = "greeting",
    )
    alt_linux = struct(
        name = "greeting_alt_linux",
        platforms = {"linux": {"pluginClass": "GreetingAltLinuxPlugin"}},
        implements = "greeting",
        direct = True,
    )
    linux_cc = make_linux_registrant_content([umbrella, default_linux, alt_linux])
    asserts.true(env, "greeting_alt_linux_plugin_register_with_registrar(" in linux_cc, linux_cc)
    asserts.false(env, "greeting_linux_plugin_register_with_registrar(" in linux_cc, linux_cc)

    asserts.equals(env, [], collect_native_registrant_plugins([struct(name = "ffi", platforms = {"linux": {"ffiPlugin": True}})], "linux"))
    return unittest.end(env)

_t24_test = unittest.make(_desktop_registrants_sorted_and_skip_ffi_test_impl)
_t25_test = unittest.make(_desktop_registrants_empty_and_federated_test_impl)

def plugin_registrant_test_suite(name):
    small_unittest_suite(
        name,
        _t0_test,
        _t1_test,
        _t2_test,
        _t3_test,
        _t4_test,
        _t5_test,
        _t6_test,
        _t8_test,
        _t9_test,
        _t10_test,
        _t12_test,
        _t13_test,
        _t15_test,
        _t16_test,
        _t17_test,
        _t18_test,
        _t19_test,
        _t20_test,
        _t21_test,
        _t22_test,
        _t23_test,
        _t24_test,
        _t25_test,
    )
