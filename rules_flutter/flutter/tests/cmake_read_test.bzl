"""Pure Starlark unit tests for `cmake_read.bzl` and `flutter_pub_windows_libs.bzl`."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:cmake_read.bzl", "read_windows_cmake")
load(
    "//flutter/private:flutter_pub_windows_libs.bzl",
    "normalize_windows_link_libs",
    "windows_link_libs_lock_error",
    "windows_link_libs_overlay_error",
    "windows_link_libs_sources_error",
)
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _assert_clean_libs(env, result, expected_libs):
    asserts.equals(env, [], result.unsupported, "expected no unsupported diagnostics, got %r" % (result.unsupported,))
    asserts.equals(env, expected_libs, result.libs)

def _url_launcher_windows_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake = """
cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "url_launcher_windows")
project(${PROJECT_NAME} LANGUAGES CXX)

set(PLUGIN_NAME "url_launcher_windows_plugin")

add_library(${PLUGIN_NAME} SHARED
  "url_launcher_plugin.cpp"
  "system_apis.cpp"
  "messages.g.cpp"
)
apply_standard_settings(${PLUGIN_NAME})
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin shlwapi)
set(url_launcher_windows_bundled_libraries "" PARENT_SCOPE)

set(TEST_RUNNER "${PROJECT_NAME}_test")
enable_testing()
if(${include_${PROJECT_NAME}_tests})
  include(FetchContent)
  FetchContent_Declare(googletest URL https://example.com/gtest.zip)
  target_link_libraries(${TEST_RUNNER} PRIVATE flutter_wrapper_app gtest_main gmock)
endif()
"""
    _assert_clean_libs(env, read_windows_cmake("url_launcher_windows", cmake), ["shlwapi"])
    return unittest.end(env)

def _connectivity_plus_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake = """
cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "connectivity_plus")
project(${PROJECT_NAME} LANGUAGES CXX)
set(PLUGIN_NAME "connectivity_plus_plugin")
add_library(${PLUGIN_NAME} SHARED "connectivity_plus_plugin.cpp")
target_link_libraries(${PLUGIN_NAME} PRIVATE
  flutter
  flutter_wrapper_plugin
  iphlpapi.lib
  wlanapi
)
"""
    _assert_clean_libs(env, read_windows_cmake("connectivity_plus", cmake), ["iphlpapi", "wlanapi"])
    return unittest.end(env)

def _share_plus_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake = """
cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "share_plus")
project(${PROJECT_NAME} LANGUAGES CXX)
set(PLUGIN_NAME "${PROJECT_NAME}_plugin")
add_library(${PLUGIN_NAME} SHARED "share_plus_windows_plugin.cpp")
target_link_libraries(${PLUGIN_NAME} PRIVATE
  flutter
  flutter_wrapper_plugin
  shlwapi
  runtimeobject
  propsys.LIB
)
"""
    _assert_clean_libs(env, read_windows_cmake("share_plus", cmake), ["shlwapi", "runtimeobject", "propsys"])
    return unittest.end(env)

def _window_manager_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake = """
cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "window_manager")
project(${PROJECT_NAME} LANGUAGES CXX)
set(PLUGIN_NAME "window_manager_plugin")
add_library(${PLUGIN_NAME} SHARED "window_manager_plugin.cpp")
target_link_libraries(${PLUGIN_NAME} PRIVATE
  flutter
  flutter_wrapper_plugin
  dwmapi.lib
  uxtheme.lib
)
"""
    _assert_clean_libs(env, read_windows_cmake("window_manager", cmake), ["dwmapi", "uxtheme"])
    return unittest.end(env)

def _path_provider_windows_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake = """
cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "path_provider_windows")
project(${PROJECT_NAME} LANGUAGES CXX)
set(PLUGIN_NAME "path_provider_windows_plugin")
add_library(${PLUGIN_NAME} SHARED "path_provider_windows_plugin.cpp")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin)
if(${include_${PROJECT_NAME}_tests})
  enable_testing()
  target_link_libraries(${TEST_RUNNER} PRIVATE gtest gtest_main gmock gmock_main)
endif()
"""
    _assert_clean_libs(env, read_windows_cmake("path_provider_windows", cmake), [])
    return unittest.end(env)

def _file_selector_windows_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake = """
cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "file_selector_windows")
project(${PROJECT_NAME} LANGUAGES CXX)
set(PLUGIN_NAME "file_selector_windows_plugin")
add_library(${PLUGIN_NAME} SHARED "file_selector_windows.cpp")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin)

if(${include_${PROJECT_NAME}_tests})
  if(WIN32)
    target_link_libraries(${TEST_RUNNER} PRIVATE flutter flutter_wrapper_plugin shlwapi gtest_main gmock)
  endif()
endif()
"""
    _assert_clean_libs(env, read_windows_cmake("file_selector_windows", cmake), [])
    return unittest.end(env)

def _flutter_secure_storage_windows_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake = """
cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "flutter_secure_storage_windows")
project(${PROJECT_NAME} LANGUAGES CXX)
set(PLUGIN_NAME "flutter_secure_storage_windows_plugin")
add_library(${PLUGIN_NAME} SHARED "flutter_secure_storage_windows_plugin.cpp")
if(MSVC)
  target_compile_options(${PLUGIN_NAME} PRIVATE /W4)
endif()
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin crypt32.lib)
"""
    _assert_clean_libs(env, read_windows_cmake("flutter_secure_storage_windows", cmake), ["crypt32"])
    return unittest.end(env)

def _bitsdojo_window_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake = """
cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "bitsdojo_window_windows")
project(${PROJECT_NAME} LANGUAGES CXX)
set(PLUGIN_NAME "bitsdojo_window_windows_plugin")
add_library(${PLUGIN_NAME} STATIC "bitsdojo_window_plugin.cpp")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin dwmapi)
"""
    _assert_clean_libs(env, read_windows_cmake("bitsdojo_window_windows", cmake), ["dwmapi"])
    return unittest.end(env)

def _webview_windows_nuget_unsupported_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake = """
cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "webview_windows")
project(${PROJECT_NAME} LANGUAGES CXX)
set(PLUGIN_NAME "webview_windows_plugin")
find_program(NUGET_EXE NAMES nuget)
execute_process(COMMAND ${NUGET_EXE} install Microsoft.Web.WebView2)
add_library(${PLUGIN_NAME} SHARED "webview_windows_plugin.cpp")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin Microsoft::WebView2)
"""
    res = read_windows_cmake("webview_windows", cmake)
    asserts.true(env, len(res.unsupported) >= 2, res.unsupported)
    joined = "\n".join(res.unsupported)
    asserts.true(env, "webview_windows" in joined, joined)
    asserts.true(env, "windows/CMakeLists.txt:6" in joined, joined)
    asserts.true(env, "NuGet" in joined or "find_program" in joined, joined)
    asserts.true(env, "Microsoft::WebView2" in joined, joined)
    return unittest.end(env)

def _sqlite3_fetchcontent_unsupported_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake = """
cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "sqlite3_flutter_libs")
project(${PROJECT_NAME} LANGUAGES CXX)
include(FetchContent)
FetchContent_Declare(sqlite3 URL https://sqlite.org/sqlite-amalgamation.zip)
FetchContent_MakeAvailable(sqlite3)
add_library(${PROJECT_NAME}_plugin SHARED "sqlite3_flutter_libs_plugin.c")
target_link_libraries(${PROJECT_NAME}_plugin PRIVATE flutter flutter_wrapper_plugin)
"""
    res = read_windows_cmake("sqlite3_flutter_libs", cmake)
    asserts.true(env, len(res.unsupported) >= 2, res.unsupported)
    joined = "\n".join(res.unsupported)
    asserts.true(env, "sqlite3_flutter_libs" in joined, joined)
    asserts.true(env, "windows/CMakeLists.txt:5" in joined, joined)
    asserts.true(env, "FetchContent" in joined, joined)
    return unittest.end(env)

def _unresolved_vars_and_imported_target_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake = """
cmake_minimum_required(VERSION 3.14)
set(PLUGIN_NAME "custom_plugin")
add_library(external_sdk STATIC IMPORTED)
add_library(${PLUGIN_NAME} SHARED "plugin.cpp")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter ${EXTRA_NATIVE_LIBS} shlwapi)
"""
    res = read_windows_cmake("custom_plugin", cmake)
    asserts.equals(env, ["shlwapi"], res.libs)
    asserts.equals(env, 2, len(res.unsupported), res.unsupported)
    asserts.true(env, "custom_plugin" in res.unsupported[0], res.unsupported[0])
    asserts.true(env, "windows/CMakeLists.txt:4" in res.unsupported[0], res.unsupported[0])
    asserts.true(env, "${EXTRA_NATIVE_LIBS}" in res.unsupported[1], res.unsupported[1])
    asserts.true(env, "windows/CMakeLists.txt:6" in res.unsupported[1], res.unsupported[1])
    return unittest.end(env)

def _comments_dedup_and_ignored_libs_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake = """
# FetchContent_Declare(ignored_comment)
#[[
  target_link_libraries(${PLUGIN_NAME} PRIVATE bad_comment_lib)
]]
set(PROJECT_NAME "demo")
set(PLUGIN_NAME "${PROJECT_NAME}_plugin")
add_library(internal_helper STATIC "helper.cpp")
add_library(${PLUGIN_NAME} SHARED "demo.cpp")
target_link_libraries(${PLUGIN_NAME}
  PUBLIC flutter flutter_wrapper_plugin flutter_wrapper_app
  PRIVATE internal_helper Shlwapi.lib shlwapi ws2_32.LIB gtest gmock
)
"""
    _assert_clean_libs(env, read_windows_cmake("demo", cmake), ["Shlwapi", "ws2_32"])
    return unittest.end(env)

def _windows_link_libs_helpers_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        ["shlwapi.lib", "ws2_32.lib"],
        normalize_windows_link_libs(["shlwapi", "SHLWAPI.LIB", "ws2_32.lib"]),
    )
    asserts.equals(
        env,
        "",
        windows_link_libs_lock_error(
            {"url_launcher_windows": ["shlwapi", "ws2_32.lib"]},
            ["url_launcher_windows", "flutter"],
            ["flutter"],
        ),
    )
    missing_err = windows_link_libs_lock_error(
        {"typo_pkg": ["shlwapi"]},
        ["url_launcher_windows"],
    )
    asserts.true(env, "typo_pkg" in missing_err, missing_err)
    sdk_err = windows_link_libs_lock_error(
        {"flutter": ["user32"]},
        ["flutter"],
        ["flutter"],
    )
    asserts.true(env, "Flutter SDK package" in sdk_err, sdk_err)
    bad_lib_err = windows_link_libs_lock_error(
        {"url_launcher_windows": ["C:/foo/bar.lib"]},
        ["url_launcher_windows"],
    )
    asserts.true(env, "url_launcher_windows" in bad_lib_err, bad_lib_err)
    asserts.true(
        env,
        "overlay" in windows_link_libs_overlay_error("url_launcher_windows", True, True),
    )
    asserts.true(
        env,
        "no Windows sources" in windows_link_libs_sources_error("url_launcher_windows", True, ""),
    )
    asserts.equals(env, "", windows_link_libs_sources_error("url_launcher_windows", False, ""))
    return unittest.end(env)

_url_launcher_windows_test = unittest.make(_url_launcher_windows_test_impl)
_connectivity_plus_test = unittest.make(_connectivity_plus_test_impl)
_share_plus_test = unittest.make(_share_plus_test_impl)
_window_manager_test = unittest.make(_window_manager_test_impl)
_path_provider_windows_test = unittest.make(_path_provider_windows_test_impl)
_file_selector_windows_test = unittest.make(_file_selector_windows_test_impl)
_flutter_secure_storage_windows_test = unittest.make(_flutter_secure_storage_windows_test_impl)
_bitsdojo_window_test = unittest.make(_bitsdojo_window_test_impl)
_webview_windows_nuget_unsupported_test = unittest.make(_webview_windows_nuget_unsupported_test_impl)
_sqlite3_fetchcontent_unsupported_test = unittest.make(_sqlite3_fetchcontent_unsupported_test_impl)
_unresolved_vars_and_imported_target_test = unittest.make(_unresolved_vars_and_imported_target_test_impl)
_comments_dedup_and_ignored_libs_test = unittest.make(_comments_dedup_and_ignored_libs_test_impl)
_windows_link_libs_helpers_test = unittest.make(_windows_link_libs_helpers_test_impl)

def cmake_read_test_suite(name):
    small_unittest_suite(
        name,
        _url_launcher_windows_test,
        _connectivity_plus_test,
        _share_plus_test,
        _window_manager_test,
        _path_provider_windows_test,
        _file_selector_windows_test,
        _flutter_secure_storage_windows_test,
        _bitsdojo_window_test,
        _webview_windows_nuget_unsupported_test,
        _sqlite3_fetchcontent_unsupported_test,
        _unresolved_vars_and_imported_target_test,
        _comments_dedup_and_ignored_libs_test,
        _windows_link_libs_helpers_test,
    )
