"""Unit tests for the beta notice of Windows and Linux apps and the registrar names the registrant check wants."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:desktop_beta.bzl", "DESKTOP_LIMITS_URL", "desktop_beta_notice", "registrant_check")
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

def _registrant_check_exclude_plugins_test_impl(ctx):
    env = unittest.begin(ctx)
    extra_linux = _plugin("extra_linux_plugin", {"linux": {"pluginClass": "ExtraLinuxPlugin"}})
    src = ctx.file._src

    def _run_case(exclude_plugins):
        recorded_args = []
        runs = []

        def _make_args():
            entries = []
            recorded_args.append(entries)
            return struct(add = lambda *xs: entries.append(xs))

        fake_ctx = struct(
            label = ctx.label,
            disabled_features = [],
            attr = struct(
                application = {FlutterApplicationInfo: struct(plugins = [_URL_LAUNCHER_LINUX, extra_linux])},
                _registrant_check = src,
            ),
            executable = struct(_registrant_check = src),
            toolchains = {
                "@rules_dart//dart:exec_tools_toolchain_type": struct(
                    dart_sdk_info = struct(dart = src, runtime_files = depset()),
                ),
            },
            actions = struct(
                declare_file = lambda name: struct(short_path = name),
                args = _make_args,
                run = lambda **kw: runs.append(kw),
            ),
        )
        stamps = registrant_check(fake_ctx, [src], "linux", exclude_plugins = exclude_plugins)
        plugin_args = [
            entry[1]
            for entries in recorded_args
            for entry in entries
            if len(entry) >= 2 and entry[0] == "--plugin"
        ]
        return stamps, runs, plugin_args

    stamps_filtered, runs_filtered, plugins_filtered = _run_case(["url_launcher_linux"])
    asserts.equals(env, 1, len(stamps_filtered))
    asserts.equals(env, 1, len(runs_filtered))
    asserts.equals(
        env,
        ["extra_linux_plugin=extra_linux_plugin_register_with_registrar"],
        plugins_filtered,
    )

    stamps_all_excluded, runs_all_excluded, plugins_all_excluded = _run_case([
        "url_launcher_linux",
        "extra_linux_plugin",
    ])
    asserts.equals(env, [], stamps_all_excluded)
    asserts.equals(env, [], runs_all_excluded)
    asserts.equals(env, [], plugins_all_excluded)

    stamps_none, runs_none, plugins_none = _run_case([])
    asserts.equals(env, 1, len(stamps_none))
    asserts.equals(env, 1, len(runs_none))
    asserts.equals(
        env,
        [
            "extra_linux_plugin=extra_linux_plugin_register_with_registrar",
            "url_launcher_linux=url_launcher_plugin_register_with_registrar",
        ],
        plugins_none,
    )
    return unittest.end(env)

_no_plugins_test = unittest.make(_no_plugins_test_impl)
_path_provider_windows_test = unittest.make(_path_provider_windows_test_impl)
_without_path_provider_windows_test = unittest.make(_without_path_provider_windows_test_impl)
_path_provider_windows_not_on_linux_test = unittest.make(_path_provider_windows_not_on_linux_test_impl)
_ffi_plugin_test = unittest.make(_ffi_plugin_test_impl)
_only_jni_test = unittest.make(_only_jni_test_impl)
_ffi_on_another_system_test = unittest.make(_ffi_on_another_system_test_impl)
_registrar_functions_test = unittest.make(_registrar_functions_test_impl)
_registrant_check_exclude_plugins_test = unittest.make(
    _registrant_check_exclude_plugins_test_impl,
    attrs = {"_src": attr.label(default = "desktop_beta_test.bzl", allow_single_file = True)},
)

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
        _registrant_check_exclude_plugins_test,
    )
