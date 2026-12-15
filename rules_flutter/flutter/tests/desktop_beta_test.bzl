"""Unit tests for the beta notice of Windows and Linux apps and the registrar names the registrant check wants."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:desktop_beta.bzl", "DESKTOP_LIMITS_URL", "desktop_beta_notice")
load("//flutter/private:plugin_registrant.bzl", "desktop_registrar_functions")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_OFF = "  Turn this off: --@rules_flutter//flutter:desktop_beta_notice=false"

def _plugin(name, platforms):
    return struct(name = name, platforms = platforms)

_PATH_PROVIDER_WINDOWS = _plugin("path_provider_windows", {"windows": {"dartPluginClass": "PathProviderWindows"}})
_SODIUM = _plugin("sodium_libs", {
    "linux": {"ffiPlugin": True},
    "windows": {"ffiPlugin": True},
})
_JNI = _plugin("jni", {
    "android": {"ffiPlugin": True},
    "linux": {"ffiPlugin": True},
    "windows": {"ffiPlugin": True},
})
_URL_LAUNCHER_LINUX = _plugin("url_launcher_linux", {"linux": {"pluginClass": "UrlLauncherPlugin"}})
_URL_LAUNCHER_WINDOWS = _plugin("url_launcher_windows", {"windows": {"pluginClass": "UrlLauncherWindows"}})

def _no_plugins_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        "//app:my_app_linux: Linux apps are beta in rules_flutter. Known limits: %s\n%s" % (DESKTOP_LIMITS_URL, _OFF),
        desktop_beta_notice("//app:my_app_linux", "linux", "my_app_linux", []),
    )
    return unittest.end(env)

def _path_provider_windows_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        "\n".join([
            "//:my_app_windows: Windows apps are beta in rules_flutter. Known limits: " + DESKTOP_LIMITS_URL,
            "  - data folder: %APPDATA%\\my_app. Stock Flutter uses CompanyName and ProductName of Runner.rc.",
            _OFF,
        ]),
        desktop_beta_notice("//:my_app_windows", "windows", "my_app", [_PATH_PROVIDER_WINDOWS]),
    )
    return unittest.end(env)

def _without_path_provider_windows_test_impl(ctx):
    env = unittest.begin(ctx)
    text = desktop_beta_notice("//:w", "windows", "w", [_URL_LAUNCHER_WINDOWS])
    asserts.false(env, "data folder" in text, text)
    asserts.equals(env, 2, len(text.split("\n")), text)
    return unittest.end(env)

def _path_provider_windows_not_on_linux_test_impl(ctx):
    env = unittest.begin(ctx)
    text = desktop_beta_notice("//:l", "linux", "l", [_PATH_PROVIDER_WINDOWS])
    asserts.false(env, "data folder" in text, text)
    return unittest.end(env)

def _ffi_plugin_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        "\n".join([
            "//:my_app_windows: Windows apps are beta in rules_flutter. Known limits: " + DESKTOP_LIMITS_URL,
            "  - data folder: %APPDATA%\\my_app_windows. Stock Flutter uses CompanyName and ProductName of Runner.rc.",
            "  - FFI plugins: sodium_libs. Check that their libraries are in the bundle.",
            _OFF,
        ]),
        desktop_beta_notice("//:my_app_windows", "windows", "my_app_windows", [_JNI, _SODIUM, _PATH_PROVIDER_WINDOWS, _SODIUM]),
    )
    return unittest.end(env)

def _only_jni_test_impl(ctx):
    env = unittest.begin(ctx)
    for platform in ("linux", "windows"):
        text = desktop_beta_notice("//:a", platform, "a", [_JNI])
        asserts.false(env, "FFI" in text, text)
    return unittest.end(env)

def _ffi_on_another_system_test_impl(ctx):
    env = unittest.begin(ctx)
    android_only = _plugin("android_ffi", {"android": {"ffiPlugin": True}})
    text = desktop_beta_notice("//:a", "linux", "a", [android_only])
    asserts.false(env, "FFI" in text, text)
    return unittest.end(env)

def _registrar_functions_test_impl(ctx):
    env = unittest.begin(ctx)
    plugins = [_URL_LAUNCHER_LINUX, _URL_LAUNCHER_WINDOWS, _SODIUM, _PATH_PROVIDER_WINDOWS]
    asserts.equals(
        env,
        [struct(name = "url_launcher_linux", function = "url_launcher_plugin_register_with_registrar")],
        desktop_registrar_functions(plugins, "linux"),
    )
    asserts.equals(
        env,
        [struct(name = "url_launcher_windows", function = "UrlLauncherWindowsRegisterWithRegistrar")],
        desktop_registrar_functions(plugins, "windows"),
    )
    asserts.equals(env, [], desktop_registrar_functions([], "linux"))
    return unittest.end(env)

_no_plugins_test = unittest.make(_no_plugins_test_impl)
_path_provider_windows_test = unittest.make(_path_provider_windows_test_impl)
_without_path_provider_windows_test = unittest.make(_without_path_provider_windows_test_impl)
_path_provider_windows_not_on_linux_test = unittest.make(_path_provider_windows_not_on_linux_test_impl)
_ffi_plugin_test = unittest.make(_ffi_plugin_test_impl)
_only_jni_test = unittest.make(_only_jni_test_impl)
_ffi_on_another_system_test = unittest.make(_ffi_on_another_system_test_impl)
_registrar_functions_test = unittest.make(_registrar_functions_test_impl)

def desktop_beta_test_suite(name):
    small_unittest_suite(
        name,
        _no_plugins_test,
        _path_provider_windows_test,
        _without_path_provider_windows_test,
        _path_provider_windows_not_on_linux_test,
        _ffi_plugin_test,
        _only_jni_test,
        _ffi_on_another_system_test,
        _registrar_functions_test,
    )
