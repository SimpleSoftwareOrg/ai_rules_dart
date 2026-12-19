"""Pure Starlark unit tests for `cmake_read.bzl` and `flutter_pub_windows_libs.bzl`."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:cmake_read.bzl", "read_linux_cmake", "read_windows_cmake")
load(
    "//flutter/private:flutter_pub_linux_libs.bzl",
    "BUILTIN_LINUX_PKG_CONFIG",
    "collect_linux_pkg_config",
    "linux_pkg_config_invalid_module_reason",
    "resolve_linux_cmake_for_spoke",
)
load("//flutter/private:flutter_pub_lock_hub.bzl", "hub_desktop_libraries_bzl_content")
load(
    "//flutter/private:flutter_pub_windows_libs.bzl",
    "normalize_windows_link_libs",
    "resolve_windows_cmake_for_spoke",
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
    asserts.true(env, 'flutter_windows_app(exclude_plugins = ["sqlite3_flutter_libs"])' in joined, joined)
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

def _linux_pkg_check_modules_baseline_and_multi_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake = """
cmake_minimum_required(VERSION 3.10)
set(PROJECT_NAME "printing")
project(${PROJECT_NAME} LANGUAGES CXX)

find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0 glib-2.0 gio-2.0)
pkg_check_modules(GTK_PRINT REQUIRED IMPORTED_TARGET
  gtk+-unix-print-3.0>=3.24.0
  libpulse >= 0.18.4
  epoxy
)

add_library(printing_plugin SHARED
  "printing_plugin.cc"
)
target_link_libraries(printing_plugin PRIVATE
  flutter
  PkgConfig::GTK
  PkgConfig::GTK_PRINT
  ${GTK_PRINT_LIBRARIES}
)
"""
    res = read_linux_cmake("printing", cmake)
    asserts.equals(env, [], res.unsupported)
    asserts.equals(env, [], res.optional_modules)
    asserts.equals(env, [], res.notes)
    asserts.equals(env, ["gtk+-unix-print-3.0", "libpulse", "epoxy"], res.modules)

    # Space only after operator (`libpulse>= 0.18.4`) must skip `0.18.4` rather than treating it as a module.
    res_attached = read_linux_cmake(
        "pulse_op",
        "pkg_check_modules(PULSE REQUIRED libpulse>= 0.18.4 epoxy >=1.5)\n",
    )
    asserts.equals(env, [], res_attached.unsupported)
    asserts.equals(env, ["libpulse", "epoxy"], res_attached.modules)
    return unittest.end(env)

def _linux_pkg_check_modules_optional_and_if_fallback_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake = """
cmake_minimum_required(VERSION 3.10)
project(tray_manager LANGUAGES CXX)

find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)
pkg_check_modules(OPTIONAL_PULSE libpulse)

if(USE_AYATANA)
  pkg_check_modules(APPINDICATOR REQUIRED ayatana-appindicator3-0.1>=0.5.0)
else()
  pkg_check_modules(APPINDICATOR REQUIRED appindicator3-0.1)
endif()

if(BUILD_TESTING)
  pkg_check_modules(TEST_ONLY REQUIRED gtk+-2.0)
endif()

add_library(tray_manager_plugin SHARED "tray_manager_plugin.cc")
target_link_libraries(tray_manager_plugin PRIVATE flutter PkgConfig::GTK ${OPTIONAL_PULSE_LIBRARIES} ${APPINDICATOR_LIBRARIES})
"""
    res = read_linux_cmake("tray_manager", cmake)
    asserts.equals(env, [], res.unsupported)
    asserts.equals(env, [], res.modules)
    asserts.equals(
        env,
        ["libpulse", "ayatana-appindicator3-0.1", "appindicator3-0.1"],
        res.optional_modules,
    )
    asserts.equals(env, 3, len(res.notes))
    return unittest.end(env)

def _linux_cmake_unsupported_hint_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake = """
cmake_minimum_required(VERSION 3.14)
project(custom_linux LANGUAGES CXX)
find_package(OpenGL REQUIRED)
add_library(custom_linux_plugin SHARED "plugin.cc")
"""
    res = read_linux_cmake("custom_linux", cmake)
    asserts.equals(env, 1, len(res.unsupported))
    asserts.true(env, "flutter.linux_pkg_config" in res.unsupported[0], res.unsupported[0])
    asserts.true(env, "custom_linux" in res.unsupported[0], res.unsupported[0])
    asserts.true(env, 'flutter_linux_app(exclude_plugins = ["custom_linux"])' in res.unsupported[0], res.unsupported[0])
    return unittest.end(env)

def _linux_pkg_config_helpers_and_spoke_resolution_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, None, linux_pkg_config_invalid_module_reason("libsecret-1"))
    asserts.equals(env, None, linux_pkg_config_invalid_module_reason("gtk+-unix-print-3.0"))
    asserts.true(env, linux_pkg_config_invalid_module_reason("") != None)
    asserts.true(env, linux_pkg_config_invalid_module_reason("libpulse >= 0.18") != None)
    asserts.true(env, linux_pkg_config_invalid_module_reason("epoxy=1.0") != None)

    merged = collect_linux_pkg_config([
        struct(
            name = "root",
            is_root = True,
            tags = struct(
                linux_pkg_config = [
                    struct(modules = {"libsecret-1": Label("//third_party:secret")}),
                ],
            ),
        ),
        struct(
            name = "dep_mod",
            is_root = False,
            tags = struct(linux_pkg_config = []),
        ),
    ])
    asserts.equals(env, BUILTIN_LINUX_PKG_CONFIG["epoxy"], merged["epoxy"])
    asserts.equals(env, BUILTIN_LINUX_PKG_CONFIG["libpulse"], merged["libpulse"])
    asserts.equals(env, BUILTIN_LINUX_PKG_CONFIG["gtk+-unix-print-3.0"], merged["gtk+-unix-print-3.0"])
    asserts.equals(
        env,
        "@flutter_toolchains//linux_sysroot:ayatana-appindicator3-0.1",
        BUILTIN_LINUX_PKG_CONFIG["ayatana-appindicator3-0.1"],
    )
    asserts.equals(
        env,
        "@flutter_toolchains//linux_sysroot:libsecret-1",
        BUILTIN_LINUX_PKG_CONFIG["libsecret-1"],
    )
    asserts.false(env, "appindicator3-0.1" in BUILTIN_LINUX_PKG_CONFIG)
    asserts.equals(env, str(Label("//third_party:secret")), merged["libsecret-1"])
    asserts.equals(
        env,
        BUILTIN_LINUX_PKG_CONFIG["ayatana-appindicator3-0.1"],
        merged["ayatana-appindicator3-0.1"],
    )

    desktop_bzl = hub_desktop_libraries_bzl_content(merged)
    asserts.true(env, "LINUX_PKG_CONFIG = " in desktop_bzl, desktop_bzl)

    def _spoke_ctx(cmake_text):
        return struct(
            attr = struct(desktop_libraries = "@deps//:desktop_libraries.bzl"),
            path = lambda rel: struct(exists = (rel == "linux/CMakeLists.txt")),
            read = lambda target: desktop_bzl if str(target) == "@deps//:desktop_libraries.bzl" else cmake_text,
        )

    ok_res = resolve_linux_cmake_for_spoke(
        _spoke_ctx("pkg_check_modules(DEPS REQUIRED libpulse>=0.18.4 libsecret-1 gtk+-3.0)\n"),
        "audio_secret",
        "linux",
    )
    asserts.equals(env, [], ok_res.unsupported)
    asserts.equals(env, ["libpulse", "libsecret-1"], ok_res.modules)

    tray_res = resolve_linux_cmake_for_spoke(
        _spoke_ctx("""
pkg_check_modules(APPINDICATOR IMPORTED_TARGET ayatana-appindicator3-0.1)
if(APPINDICATOR_FOUND)
  target_compile_definitions(tray_manager_plugin PRIVATE HAVE_AYATANA)
else()
  pkg_check_modules(APPINDICATOR IMPORTED_TARGET appindicator3-0.1)
endif()
"""),
        "tray_manager",
        "linux",
    )
    asserts.equals(env, [], tray_res.unsupported)
    asserts.equals(env, ["ayatana-appindicator3-0.1"], tray_res.modules)

    override_merged = collect_linux_pkg_config([
        struct(
            name = "root",
            is_root = True,
            tags = struct(
                linux_pkg_config = [
                    struct(modules = {"ayatana-appindicator3-0.1": Label("//third_party:custom_ayatana")}),
                ],
            ),
        ),
    ])
    asserts.equals(
        env,
        str(Label("//third_party:custom_ayatana")),
        override_merged["ayatana-appindicator3-0.1"],
    )

    missing_res = resolve_linux_cmake_for_spoke(
        _spoke_ctx("pkg_check_modules(DEPS REQUIRED libmissing-1)\n"),
        "missing_plugin",
        "linux",
    )
    asserts.equals(env, [], missing_res.modules)
    asserts.equals(env, 1, len(missing_res.unsupported))
    msg = missing_res.unsupported[0]
    asserts.true(env, "missing_plugin" in msg, msg)
    asserts.true(env, "libmissing-1" in msg, msg)
    asserts.true(env, "flutter.linux_pkg_config" in msg, msg)
    asserts.true(env, 'flutter_linux_app(exclude_plugins = ["missing_plugin"])' in msg, msg)
    return unittest.end(env)

def _desktop_drop_outside_srcs_and_includes_test_impl(ctx):
    """Covers `desktop_drop` 0.9.2 Linux & Windows CMake layouts referencing `../src`."""
    env = unittest.begin(ctx)
    linux_cmake = """
cmake_minimum_required(VERSION 3.10)
set(PROJECT_NAME "desktop_drop")
project(${PROJECT_NAME} LANGUAGES CXX)

set(PLUGIN_NAME "desktop_drop_plugin")

add_library(${PLUGIN_NAME} SHARED
  "desktop_drop_plugin.cc"
  "${CMAKE_CURRENT_SOURCE_DIR}/../src/desktop_drop_ffi.cc"
  "${CMAKE_CURRENT_SOURCE_DIR}/../src/desktop_drop_ffi.h"
)
apply_standard_settings(${PLUGIN_NAME})
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(${PLUGIN_NAME} PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}/../src")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter)
target_link_libraries(${PLUGIN_NAME} PRIVATE PkgConfig::GTK)
"""
    lres = read_linux_cmake("desktop_drop", linux_cmake)
    asserts.equals(env, [], lres.unsupported)
    asserts.equals(env, ["src/desktop_drop_ffi.cc"], lres.outside_srcs)
    asserts.equals(env, [], lres.outside_hdrs)
    asserts.equals(env, ["src"], lres.outside_hdr_dirs)
    asserts.equals(env, ["src"], lres.extra_includes)

    win_cmake = """
cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "desktop_drop")
project(${PROJECT_NAME} LANGUAGES CXX)
set(PLUGIN_NAME "desktop_drop_plugin")

add_library(${PLUGIN_NAME} SHARED
  "desktop_drop_plugin.cpp"
  "${CMAKE_CURRENT_SOURCE_DIR}/../src/desktop_drop_ffi.cc"
)
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(${PLUGIN_NAME} PRIVATE
  "${CMAKE_CURRENT_SOURCE_DIR}/../src")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin ole32 shell32)
"""
    wres = read_windows_cmake("desktop_drop", win_cmake)
    asserts.equals(env, [], wres.unsupported)
    asserts.equals(env, ["ole32", "shell32"], wres.libs)
    asserts.equals(env, ["src/desktop_drop_ffi.cc"], wres.outside_srcs)
    asserts.equals(env, [], wres.outside_hdrs)
    asserts.equals(env, ["src"], wres.outside_hdr_dirs)
    asserts.equals(env, ["src"], wres.extra_includes)
    return unittest.end(env)

def _cmake_set_vars_public_includes_and_compaction_test_impl(ctx):
    """Literal `set(...)`, `PUBLIC` includes (including package root), and subdir compaction."""
    env = unittest.begin(ctx)
    cmake = """
set(PROJECT_NAME "my_plugin")
set(PLUGIN_NAME "${PROJECT_NAME}_plugin")
set(SHARED_SRCS "../src/a.cc" "../src/sub/b.c" "../root_helper.cc" "../root_helper.h")

pkg_check_modules(EPOXY REQUIRED epoxy)
add_library(${PLUGIN_NAME} SHARED ${SHARED_SRCS} "local.cc")
target_include_directories(${PLUGIN_NAME} PUBLIC
  "${CMAKE_CURRENT_SOURCE_DIR}/.."
  "${CMAKE_CURRENT_SOURCE_DIR}/../common/include"
  "${CMAKE_CURRENT_SOURCE_DIR}/../src"
)
target_include_directories(${PLUGIN_NAME} PRIVATE ${EPOXY_INCLUDE_DIRS})
"""
    res = read_linux_cmake("my_plugin", cmake)
    asserts.equals(env, [], res.unsupported)
    asserts.equals(env, ["epoxy"], res.modules)
    asserts.equals(env, ["src/a.cc", "src/sub/b.c", "root_helper.cc"], res.outside_srcs)
    asserts.equals(env, ["root_helper.h"], res.outside_hdrs)
    asserts.equals(env, ["src", "common/include"], res.outside_hdr_dirs)
    asserts.equals(env, [".", "common/include", "src"], res.extra_includes)
    return unittest.end(env)

def _cmake_outside_errors_and_standard_no_outside_test_impl(ctx):
    """Flags out-of-package paths, genexprs, unknown vars, add_subdirectory; keeps standard clean."""
    env = unittest.begin(ctx)
    bad_cmake = """
set(PLUGIN_NAME "bad_drop")
add_subdirectory("../third_party")
add_library(${PLUGIN_NAME} SHARED
  "../../outside/escape.cc"
  "$<$<CONFIG:Debug>:../src/dbg.cc>"
  "${UNKNOWN_SRC_VAR}"
)
target_include_directories(${PLUGIN_NAME} PRIVATE
  "../../outside/include"
  "${UNKNOWN_INC_VAR}"
)
"""
    res = read_linux_cmake("bad_drop", bad_cmake)
    joined = "\n".join(res.unsupported)
    asserts.equals(env, 6, len(res.unsupported), joined)
    asserts.true(env, "bad_drop" in joined, joined)
    asserts.true(env, "linux/CMakeLists.txt:3" in joined and "add_subdirectory" in joined, joined)
    asserts.true(env, "outside the package" in joined and "../../outside/escape.cc" in joined, joined)
    asserts.true(env, "$<$<CONFIG:Debug>:../src/dbg.cc>" in joined, joined)
    asserts.true(env, "${UNKNOWN_SRC_VAR}" in joined, joined)
    asserts.true(env, "outside the package" in joined and "../../outside/include" in joined, joined)
    asserts.true(env, "${UNKNOWN_INC_VAR}" in joined, joined)

    std_cmake = """
set(PLUGIN_NAME "plain_plugin")
add_library(${PLUGIN_NAME} SHARED "plain_plugin.cc" "plain_plugin.h")
target_include_directories(${PLUGIN_NAME} INTERFACE "${CMAKE_CURRENT_SOURCE_DIR}/include")
"""
    sres = read_linux_cmake("plain_plugin", std_cmake)
    asserts.equals(env, [], sres.unsupported)
    asserts.equals(env, [], sres.outside_srcs)
    asserts.equals(env, [], sres.outside_hdrs)
    asserts.equals(env, [], sres.outside_hdr_dirs)
    asserts.equals(env, [], sres.extra_includes)
    return unittest.end(env)

def _resolve_spoke_cmake_only_and_override_outside_test_impl(ctx):
    """Spoke resolvers probe CMakeLists when `allow_cmake_only=True` and preserve outside srcs on override."""
    env = unittest.begin(ctx)
    linux_cmake = """
set(PLUGIN_NAME "cmake_only_linux")
add_library(${PLUGIN_NAME} SHARED "${CMAKE_CURRENT_SOURCE_DIR}/../src/only.cc")
target_include_directories(${PLUGIN_NAME} PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../src")
"""
    lctx = struct(
        attr = struct(),
        path = lambda rel: struct(exists = (rel == "linux/CMakeLists.txt")),
        read = lambda _p: linux_cmake,
    )
    asserts.equals(env, [], resolve_linux_cmake_for_spoke(lctx, "cmake_only_linux", "").outside_srcs)
    lres = resolve_linux_cmake_for_spoke(lctx, "cmake_only_linux", "", allow_cmake_only = True)
    asserts.equals(env, ["src/only.cc"], lres.outside_srcs)
    asserts.equals(env, ["src"], lres.extra_includes)

    win_cmake = """
set(PLUGIN_NAME "cmake_only_win")
include(FetchContent)
FetchContent_Declare(something URL https://example.com/a.zip)
add_library(${PLUGIN_NAME} SHARED "${CMAKE_CURRENT_SOURCE_DIR}/../src/only.cpp")
target_include_directories(${PLUGIN_NAME} PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../src")
"""
    wctx = struct(
        attr = struct(has_windows_link_libs = True, windows_link_libs = ["shlwapi"]),
        path = lambda rel: struct(exists = (rel == "windows/CMakeLists.txt")),
        read = lambda _p: win_cmake,
    )
    wres = resolve_windows_cmake_for_spoke(wctx, "cmake_only_win", "", allow_cmake_only = True)
    asserts.equals(env, ["shlwapi.lib"], wres.linkopts)
    asserts.equals(env, [], wres.unsupported)
    asserts.equals(env, ["src/only.cpp"], wres.outside_srcs)
    asserts.equals(env, ["src"], wres.extra_includes)
    return unittest.end(env)

def _flutter_plugin_template_list_append_test_impl(ctx):
    """The CMake files `flutter create -t plugin` writes (Flutter 3.47.7) stay clean on both platforms."""
    env = unittest.begin(ctx)
    linux_cmake = """
cmake_minimum_required(VERSION 3.10)
set(PROJECT_NAME "tpl_plugin")
project(${PROJECT_NAME} LANGUAGES CXX)
set(PLUGIN_NAME "tpl_plugin_plugin")
list(APPEND PLUGIN_SOURCES
  "tpl_plugin_plugin.cc"
)
add_library(${PLUGIN_NAME} SHARED
  ${PLUGIN_SOURCES}
)
apply_standard_settings(${PLUGIN_NAME})
set_target_properties(${PLUGIN_NAME} PROPERTIES
  CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter)
target_link_libraries(${PLUGIN_NAME} PRIVATE PkgConfig::GTK)
"""
    lres = read_linux_cmake("tpl_plugin", linux_cmake)
    asserts.equals(env, [], lres.unsupported)
    asserts.equals(env, [], lres.outside_srcs)
    asserts.equals(env, [], lres.extra_includes)
    windows_cmake = """
cmake_minimum_required(VERSION 3.14)
set(PROJECT_NAME "tpl_plugin")
project(${PROJECT_NAME} LANGUAGES CXX)
set(PLUGIN_NAME "tpl_plugin_plugin")
list(APPEND PLUGIN_SOURCES
  "tpl_plugin_plugin.cpp"
  "tpl_plugin_plugin.h"
)
add_library(${PLUGIN_NAME} SHARED
  "include/tpl_plugin/tpl_plugin_plugin_c_api.h"
  "tpl_plugin_plugin_c_api.cpp"
  ${PLUGIN_SOURCES}
)
apply_standard_settings(${PLUGIN_NAME})
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin)
"""
    wres = read_windows_cmake("tpl_plugin", windows_cmake)
    asserts.equals(env, [], wres.unsupported)
    asserts.equals(env, [], wres.outside_srcs)
    asserts.equals(env, [], wres.extra_includes)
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
_linux_pkg_check_modules_baseline_and_multi_test = unittest.make(_linux_pkg_check_modules_baseline_and_multi_test_impl)
_linux_pkg_check_modules_optional_and_if_fallback_test = unittest.make(_linux_pkg_check_modules_optional_and_if_fallback_test_impl)
_linux_cmake_unsupported_hint_test = unittest.make(_linux_cmake_unsupported_hint_test_impl)
_linux_pkg_config_helpers_and_spoke_resolution_test = unittest.make(_linux_pkg_config_helpers_and_spoke_resolution_test_impl)
_desktop_drop_outside_srcs_and_includes_test = unittest.make(_desktop_drop_outside_srcs_and_includes_test_impl)
_cmake_set_vars_public_includes_and_compaction_test = unittest.make(_cmake_set_vars_public_includes_and_compaction_test_impl)
_cmake_outside_errors_and_standard_no_outside_test = unittest.make(_cmake_outside_errors_and_standard_no_outside_test_impl)
_resolve_spoke_cmake_only_and_override_outside_test = unittest.make(_resolve_spoke_cmake_only_and_override_outside_test_impl)
_flutter_plugin_template_list_append_test = unittest.make(_flutter_plugin_template_list_append_test_impl)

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
        _linux_pkg_check_modules_baseline_and_multi_test,
        _linux_pkg_check_modules_optional_and_if_fallback_test,
        _linux_cmake_unsupported_hint_test,
        _linux_pkg_config_helpers_and_spoke_resolution_test,
        _desktop_drop_outside_srcs_and_includes_test,
        _cmake_set_vars_public_includes_and_compaction_test,
        _cmake_outside_errors_and_standard_no_outside_test,
        _resolve_spoke_cmake_only_and_override_outside_test,
        _flutter_plugin_template_list_append_test,
    )
