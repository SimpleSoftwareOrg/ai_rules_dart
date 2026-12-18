"""Unit and analysis tests for Windows plugin CMake linking, defines, and target scoping (#455)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter:defs.bzl", "flutter_application", "flutter_pub_packages", "flutter_test")
load(
    "//flutter:linux.bzl",
    "flutter_linux_engine",
    "flutter_linux_registrant_gen",
    "flutter_linux_runner_lib_gen",
)
load("//flutter:providers.bzl", "FlutterInfo", "FlutterWindowsPluginInfo")
load("//flutter/private:flutter_pub_package.bzl", "make_flutter_plugin_build_content")
load("//flutter/private:flutter_pub_scc_build.bzl", "make_scc_member_build_content")
load(
    "//flutter/private:flutter_pub_windows_libs.bzl",
    "resolve_windows_cmake_for_spoke",
)
load(
    "//flutter/private:flutter_windows_application.bzl",
    "WINDOWS_WINNT_COMPILE_FLAGS",
    "windows_runner_defines",
    "windows_runner_link_flags",
)

visibility(["//flutter/tests/..."])

def _build_gen_plugin_content_test_impl(ctx):
    env = unittest.begin(ctx)
    content = make_flutter_plugin_build_content(
        name = "url_launcher_windows",
        deps = [],
        language_version = "3.4",
        plugin_platforms_json = '{"windows": {"pluginClass": "UrlLauncherWindows"}}',
        apple_macos_srcs_dirs = [],
        apple_ios_srcs_dirs = [],
        apple_macos_include_dirs = [],
        apple_ios_include_dirs = [],
        apple_macos_privacy_manifests = [],
        apple_ios_privacy_manifests = [],
        linux_src_dir = "linux",
        windows_src_dir = "windows",
        windows_linkopts = ["shlwapi.lib"],
        windows_unsupported = ['Flutter plugin "url_launcher_windows": unsupported line'],
    )
    asserts.true(env, '"@platforms//os:linux"' in content, content)
    asserts.true(env, '"@platforms//os:windows"' in content, content)
    asserts.true(env, '"@rules_flutter//flutter/private/settings:plugins_from_model_on": [],' in content, content)
    asserts.true(env, 'linkopts = [\n        "shlwapi.lib",\n    ],' in content, content)
    asserts.true(env, 'unsupported = [\n        "Flutter plugin \\"url_launcher_windows\\": unsupported line",\n    ],' in content, content)

    drop_win = make_flutter_plugin_build_content(
        name = "desktop_drop",
        deps = [],
        language_version = "3.4",
        plugin_platforms_json = '{"windows": {"pluginClass": "DesktopDropPlugin"}}',
        apple_macos_srcs_dirs = [],
        apple_ios_srcs_dirs = [],
        apple_macos_include_dirs = [],
        apple_ios_include_dirs = [],
        apple_macos_privacy_manifests = [],
        apple_ios_privacy_manifests = [],
        linux_src_dir = "",
        windows_src_dir = "windows",
        windows_linkopts = ["ole32.lib"],
        windows_outside_srcs = ["src/desktop_drop_ffi.cc"],
        windows_outside_hdr_dirs = ["src"],
        windows_extra_includes = ["src"],
    )
    asserts.true(env, '"src/desktop_drop_ffi.cc",' in drop_win, drop_win)
    asserts.true(env, '"src/**/*.h",' in drop_win, drop_win)
    asserts.true(env, 'includes = ["windows/include", "src"],' in drop_win, drop_win)
    return unittest.end(env)

def _scc_gen_plugin_content_test_impl(ctx):
    env = unittest.begin(ctx)
    content = make_scc_member_build_content(
        package_name = "win_scc",
        language_version = "3.4",
        plugin = struct(
            platforms_json = '{"windows": {"pluginClass": "WinSccPlugin"}}',
            windows_linkopts = ["crypt32.lib"],
            windows_unsupported = ["unsupported scc cmake"],
        ),
        desktop = struct(linux = "linux", windows = "windows"),
    )
    asserts.true(env, '"@platforms//os:linux"' in content, content)
    asserts.true(env, '"@platforms//os:windows"' in content, content)
    asserts.true(env, '"@rules_flutter//flutter/private/settings:plugins_from_model_on": [],' in content, content)
    asserts.true(env, 'linkopts = [\n        "crypt32.lib",\n    ],' in content, content)
    asserts.true(env, 'unsupported = [\n        "unsupported scc cmake",\n    ],' in content, content)

    drop_scc = make_scc_member_build_content(
        package_name = "drop_scc",
        language_version = "3.4",
        plugin = struct(
            platforms_json = '{"windows": {"pluginClass": "DropSccPlugin"}}',
            windows_linkopts = ["ole32.lib"],
            windows_unsupported = [],
            windows_outside_srcs = ["src/drop_scc.cc"],
            windows_outside_hdr_dirs = ["src"],
            windows_extra_includes = ["src"],
        ),
        desktop = struct(linux = "", windows = ""),
    )
    asserts.true(env, 'load("@rules_flutter//flutter:windows.bzl", "flutter_windows_plugin_library")' in drop_scc, drop_scc)
    asserts.true(env, '":drop_scc_windows",' in drop_scc, drop_scc)
    asserts.true(env, 'srcs = [\n        "src/drop_scc.cc",\n    ],' in drop_scc, drop_scc)
    asserts.true(env, 'includes = ["windows/include", "src"],' in drop_scc, drop_scc)
    return unittest.end(env)

def _windows_runner_flags_unit_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, ("/U_WIN32_WINNT", "/D_WIN32_WINNT=0x0A00"), WINDOWS_WINNT_COMPILE_FLAGS)
    asserts.equals(env, ["UNICODE", "_UNICODE", "FLUTTER_PLUGIN_IMPL"], windows_runner_defines(True))
    asserts.equals(env, ["UNICODE", "_UNICODE", "FLUTTER_PLUGIN_IMPL", "NDEBUG"], windows_runner_defines(False))
    expected_link_flags = [
        "/SUBSYSTEM:WINDOWS",
        "kernel32.lib",
        "user32.lib",
        "gdi32.lib",
        "winspool.lib",
        "shell32.lib",
        "ole32.lib",
        "oleaut32.lib",
        "uuid.lib",
        "comdlg32.lib",
        "advapi32.lib",
        "dwmapi.lib",
        "shlwapi.lib",
    ]
    asserts.equals(
        env,
        expected_link_flags,
        windows_runner_link_flags(["Dwmapi.lib", "shlwapi.lib", "SHLWAPI.LIB"]),
    )
    return unittest.end(env)

def _resolve_windows_cmake_for_spoke_override_test_impl(ctx):
    env = unittest.begin(ctx)

    def _fake_ctx(cmake_content, has_override = False, override_libs = []):
        return struct(
            attr = struct(
                has_windows_link_libs = has_override,
                windows_link_libs = override_libs,
            ),
            path = lambda p: struct(exists = p == "windows/CMakeLists.txt" and cmake_content != None),
            read = lambda _p: cmake_content,
        )

    fetch_cmake = """
set(PLUGIN_NAME "webview_windows_plugin")
include(FetchContent)
FetchContent_Declare(something URL https://example.com/a.zip)
add_library(${PLUGIN_NAME} SHARED "webview.cpp")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin shlwapi)
"""
    auto_res = resolve_windows_cmake_for_spoke(_fake_ctx(fetch_cmake), "webview_windows", "windows")
    asserts.equals(env, ["shlwapi.lib"], auto_res.linkopts)
    asserts.true(env, len(auto_res.unsupported) > 0, auto_res.unsupported)

    override_res = resolve_windows_cmake_for_spoke(
        _fake_ctx(fetch_cmake, has_override = True, override_libs = ["version", "shlwapi.lib"]),
        "webview_windows",
        "windows",
    )
    asserts.equals(env, ["version.lib", "shlwapi.lib"], override_res.linkopts)
    asserts.equals(env, [], override_res.unsupported)

    empty_override_res = resolve_windows_cmake_for_spoke(
        _fake_ctx(fetch_cmake, has_override = True, override_libs = []),
        "webview_windows",
        "windows",
    )
    asserts.equals(env, [], empty_override_res.linkopts)
    asserts.equals(env, [], empty_override_res.unsupported)
    return unittest.end(env)

_build_gen_plugin_content_test = unittest.make(_build_gen_plugin_content_test_impl)
_scc_gen_plugin_content_test = unittest.make(_scc_gen_plugin_content_test_impl)
_windows_runner_flags_unit_test = unittest.make(_windows_runner_flags_unit_test_impl)
_resolve_windows_cmake_for_spoke_override_test = unittest.make(_resolve_windows_cmake_for_spoke_override_test_impl)

def _plugin_lib_data_carrier_test_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[FlutterWindowsPluginInfo]
    asserts.equals(env, ("shlwapi.lib",), info.linkopts)
    asserts.equals(
        env,
        ('Flutter plugin "bad_win": windows/CMakeLists.txt:4 uses FetchContent (FetchContent_Declare), unsupported.',),
        info.unsupported,
    )
    return analysistest.end(env)

def _plugin_on_windows_collects_fields_test_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[FlutterInfo]
    entries = info.windows_plugin_libraries.to_list()
    asserts.equals(env, 1, len(entries), entries)
    asserts.equals(env, ("shlwapi.lib",), entries[0].linkopts)
    asserts.equals(
        env,
        ('Flutter plugin "bad_win": windows/CMakeLists.txt:4 uses FetchContent (FetchContent_Declare), unsupported.',),
        entries[0].unsupported,
    )
    asserts.equals(env, [], info.linux_plugin_libraries.to_list())
    return analysistest.end(env)

def _plugin_drops_desktop_libs_test_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[FlutterInfo]
    asserts.equals(env, [], info.linux_plugin_libraries.to_list())
    asserts.equals(env, [], info.windows_plugin_libraries.to_list())
    return analysistest.end(env)

def _passes_analysis_test_impl(ctx):
    env = analysistest.begin(ctx)
    return analysistest.end(env)

def _linux_runner_unsupported_fails_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "FetchContent")
    return analysistest.end(env)

_plugin_lib_data_carrier_test = analysistest.make(_plugin_lib_data_carrier_test_impl)
_plugin_on_windows_collects_fields_test = analysistest.make(
    _plugin_on_windows_collects_fields_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("//flutter/platforms:windows_x64")),
        str(Label("//flutter/private/settings:plugins_from_model")): False,
    },
)
_plugin_on_android_drops_desktop_test = analysistest.make(
    _plugin_drops_desktop_libs_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("//flutter/platforms:android_arm64")),
        str(Label("//flutter/private/settings:plugins_from_model")): False,
    },
)
_plugin_on_linux_model_drops_desktop_test = analysistest.make(
    _plugin_drops_desktop_libs_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        str(Label("//flutter/private/settings:plugins_from_model")): True,
    },
)
_plugin_on_windows_model_drops_desktop_test = analysistest.make(
    _plugin_drops_desktop_libs_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("//flutter/platforms:windows_x64")),
        str(Label("//flutter/private/settings:plugins_from_model")): True,
    },
)
_flutter_test_passes_with_unsupported_plugin_test = analysistest.make(_passes_analysis_test_impl)
_pub_packages_passes_with_unsupported_plugin_test = analysistest.make(_passes_analysis_test_impl)
_android_app_passes_with_unsupported_plugin_test = analysistest.make(
    _passes_analysis_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("//flutter/platforms:android_arm64")),
    },
)
_linux_runner_unsupported_fails_test = analysistest.make(
    _linux_runner_unsupported_fails_test_impl,
    expect_failure = True,
    config_settings = {
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
    },
)

def windows_plugin_libs_test_suite(name):
    """Registers unit and cross-platform analysis tests for #455.

    Args:
      name: Name prefix for the generated test targets and suite.
    """
    write_file(
        name = name + "_main_dart",
        out = name + "_main.dart",
        content = ["void main() {}"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_test_dart",
        out = name + "_widget_test.dart",
        content = ["void main() {}"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_pkg_graph",
        out = name + "_package_graph.json",
        content = ['{"roots": [], "packages": []}'],
        tags = ["manual"],
    )

    bad_plugin = "//flutter/tests/windows_plugin_fixture:bad_plugin"
    bad_win_lib = "//flutter/tests/windows_plugin_fixture:bad_win_lib"

    flutter_pub_packages(
        name = name + "_pub_packages",
        package_graph = ":" + name + "_pkg_graph",
        deps = [bad_plugin],
        tags = ["manual"],
    )
    flutter_application(
        name = name + "_app",
        main = ":" + name + "_main_dart",
        package_name = "my_app",
        deps = [bad_plugin],
        tags = ["manual"],
    )
    flutter_test(
        name = name + "_widget_test",
        package_name = "my_app",
        main = ":" + name + "_test_dart",
        deps = [
            bad_plugin,
            "//flutter/tests/flutter_test_analyze_fixture/fake_test_api",
        ],
        tags = ["manual"],
    )

    flutter_linux_engine(
        name = name + "_linux_engine",
        tags = ["manual"],
    )
    flutter_linux_registrant_gen(
        name = name + "_linux_registrant",
        application = ":" + name + "_app",
        tags = ["manual"],
    )
    flutter_linux_runner_lib_gen(
        name = name + "_linux_runner",
        engine = ":" + name + "_linux_engine",
        registrant = ":" + name + "_linux_registrant",
        application = ":" + name + "_app",
        tags = ["manual"],
    )

    _build_gen_plugin_content_test(name = name + "_build_gen_content", size = "small")
    _scc_gen_plugin_content_test(name = name + "_scc_gen_content", size = "small")
    _windows_runner_flags_unit_test(name = name + "_runner_flags_unit", size = "small")
    _resolve_windows_cmake_for_spoke_override_test(name = name + "_spoke_override_unit", size = "small")
    _plugin_lib_data_carrier_test(
        name = name + "_lib_data_carrier",
        size = "small",
        target_under_test = bad_win_lib,
    )
    _plugin_on_windows_collects_fields_test(
        name = name + "_on_windows_collects_fields",
        size = "small",
        target_under_test = bad_plugin,
    )
    _plugin_on_android_drops_desktop_test(
        name = name + "_on_android_drops_desktop",
        size = "small",
        target_under_test = bad_plugin,
    )
    _plugin_on_linux_model_drops_desktop_test(
        name = name + "_on_linux_model_drops_desktop",
        size = "small",
        target_under_test = bad_plugin,
    )
    _plugin_on_windows_model_drops_desktop_test(
        name = name + "_on_windows_model_drops_desktop",
        size = "small",
        target_under_test = bad_plugin,
    )
    _flutter_test_passes_with_unsupported_plugin_test(
        name = name + "_flutter_test_passes",
        size = "small",
        target_under_test = ":" + name + "_widget_test",
    )
    _pub_packages_passes_with_unsupported_plugin_test(
        name = name + "_pub_packages_passes",
        size = "small",
        target_under_test = ":" + name + "_pub_packages",
    )
    _android_app_passes_with_unsupported_plugin_test(
        name = name + "_android_app_passes",
        size = "small",
        target_under_test = ":" + name + "_app",
    )
    _linux_runner_unsupported_fails_test(
        name = name + "_linux_runner_unsupported_fails",
        size = "small",
        target_under_test = ":" + name + "_linux_runner",
        target_compatible_with = ["@platforms//os:linux"],
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_build_gen_content",
            ":" + name + "_scc_gen_content",
            ":" + name + "_runner_flags_unit",
            ":" + name + "_spoke_override_unit",
            ":" + name + "_lib_data_carrier",
            ":" + name + "_on_windows_collects_fields",
            ":" + name + "_on_android_drops_desktop",
            ":" + name + "_on_linux_model_drops_desktop",
            ":" + name + "_on_windows_model_drops_desktop",
            ":" + name + "_flutter_test_passes",
            ":" + name + "_pub_packages_passes",
            ":" + name + "_android_app_passes",
            ":" + name + "_linux_runner_unsupported_fails",
        ],
    )
