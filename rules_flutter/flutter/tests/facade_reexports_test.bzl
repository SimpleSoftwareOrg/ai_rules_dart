"""Unit tests for the symbols the public facades re-export.

Generated repositories, `e2e/` workspaces and `tests/rules_testing` load these
from `@rules_flutter//flutter:*.bzl` rather than from `flutter/private`, so a
facade that drops one breaks them at load time. Each symbol is loaded here
and asserted non-None.
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("@rules_dart//dart:providers.bzl", "DartTestRunnerInfo", "DartTestRunnerSnapshotInfo")
load("//flutter:android.bzl", "FlutterAndroidDebugKeyInfo", "android_model", "flutter_android_aar", "flutter_android_bundle", "flutter_android_debug_key", "flutter_android_pin")
load("//flutter:defs.bzl", "flutter_apple_plist_values", "flutter_dist", _defs_flutter_bundle_info = "flutter_bundle_info")
load("//flutter:extensions.bzl", _ext_android_model = "android_model", _ext_apple_model = "apple_model", _ext_flutter = "flutter")
load("//flutter:ios.bzl", "apple_model", "flutter_ios_framework", "flutter_ios_store_check_test", _ios_flutter_bundle_info = "flutter_bundle_info", _ios_swiftpm_pin = "flutter_swiftpm_pin")
load("//flutter:macos.bzl", "flutter_apple_plugin_objc_library", "flutter_apple_plugin_objc_settings", _macos_flutter_bundle_info = "flutter_bundle_info", _macos_swiftpm_pin = "flutter_swiftpm_pin")
load("//flutter:providers.bzl", "FlutterBundleInfo", "FlutterLinuxPluginInfo", "FlutterWindowsPluginInfo")
load("//flutter:toolchain.bzl", "flutter_sdk_binary")
load(
    "//flutter/internal:repositories.bzl",
    "flutter_engine_artifacts",
    "flutter_font_subset_repo",
    "flutter_host_tools_release_repo",
    "flutter_material_fonts_repo",
    "flutter_patched_sdk_product_repo",
    "flutter_sky_engine_repo",
)
load(
    "//flutter/internal:utils.bzl",
    "flutter_pub_scc_member_target",
    "pinned_download",
    "pinned_download_and_extract",
)
load("//flutter/private:flutter_pub_apple.bzl", "apple_plugin_targets")
load("//flutter/private:flutter_pub_apple_local_targets.bzl", "with_apple_local_targets")
load("//flutter/private:flutter_pub_package_helpers.bzl", "make_flutter_test_package_bzl_content")
load("//flutter/private:flutter_pub_scc_build.bzl", "make_scc_merged_spoke_build_content")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _android_facade_test_impl(ctx):
    """Asserts the Android symbols are exported on `//flutter:android.bzl`."""
    env = unittest.begin(ctx)
    asserts.true(env, android_model != None)
    asserts.true(env, flutter_android_pin != None)
    asserts.true(env, flutter_android_aar != None)
    asserts.true(env, flutter_android_bundle != None)
    asserts.true(env, flutter_android_debug_key != None)
    asserts.true(env, FlutterAndroidDebugKeyInfo != None)
    return unittest.end(env)

def _apple_facades_test_impl(ctx):
    """Asserts Apple framework and ObjC plugin symbols are exported on `ios.bzl` and `macos.bzl`."""
    env = unittest.begin(ctx)
    asserts.true(env, apple_model != None)
    asserts.true(env, flutter_apple_plist_values != None)
    asserts.true(env, flutter_dist != None)
    asserts.true(env, _defs_flutter_bundle_info != None)
    asserts.equals(env, _defs_flutter_bundle_info, _ios_flutter_bundle_info)
    asserts.equals(env, _defs_flutter_bundle_info, _macos_flutter_bundle_info)
    asserts.true(env, flutter_ios_framework != None)
    asserts.true(env, flutter_ios_store_check_test != None)
    asserts.true(env, flutter_apple_plugin_objc_library != None)
    asserts.true(env, flutter_apple_plugin_objc_settings != None)
    asserts.true(env, _ios_swiftpm_pin != None)
    asserts.equals(env, _ios_swiftpm_pin, _macos_swiftpm_pin)
    return unittest.end(env)

def _extensions_facade_test_impl(ctx):
    """Asserts `//flutter:extensions.bzl` exports `flutter`, `android_model` and `apple_model` identically to legacy paths."""
    env = unittest.begin(ctx)
    asserts.true(env, _ext_flutter != None)
    asserts.true(env, _ext_android_model != None)
    asserts.equals(env, android_model, _ext_android_model)
    asserts.true(env, _ext_apple_model != None)
    asserts.equals(env, apple_model, _ext_apple_model)
    return unittest.end(env)

def _toolchain_facade_test_impl(ctx):
    """Asserts the SDK binary rule is exported on `//flutter:toolchain.bzl`."""
    env = unittest.begin(ctx)
    asserts.true(env, flutter_sdk_binary != None)
    return unittest.end(env)

def _utils_and_repositories_facade_test_impl(ctx):
    """Asserts repo rules, SCC member target, and download helpers are exported on `//flutter/internal:*`."""
    env = unittest.begin(ctx)
    asserts.true(env, flutter_engine_artifacts != None)
    asserts.true(env, flutter_patched_sdk_product_repo != None)
    asserts.true(env, flutter_material_fonts_repo != None)
    asserts.true(env, flutter_font_subset_repo != None)
    asserts.true(env, flutter_host_tools_release_repo != None)
    asserts.true(env, flutter_sky_engine_repo != None)
    asserts.true(env, flutter_pub_scc_member_target != None)
    asserts.true(env, pinned_download != None)
    asserts.true(env, pinned_download_and_extract != None)
    return unittest.end(env)

def _providers_facade_test_impl(ctx):
    """Asserts desktop plugin and Dart test runner providers are exported on `providers.bzl`."""
    env = unittest.begin(ctx)
    asserts.true(env, FlutterBundleInfo != None)
    asserts.true(env, FlutterLinuxPluginInfo != None)
    asserts.true(env, FlutterWindowsPluginInfo != None)
    asserts.true(env, DartTestRunnerInfo != None)
    asserts.true(env, DartTestRunnerSnapshotInfo != None)
    return unittest.end(env)

def _generated_test_package_loads_test_impl(ctx):
    """Asserts generated `flutter_test_package.bzl` loads test runner providers from `dart:providers.bzl`."""
    env = unittest.begin(ctx)
    for forward in (False, True):
        providers_ctx = struct(
            path = lambda label: label,
            read = lambda _path: "DartTestRunnerSnapshotInfo",
        )
        content = make_flutter_test_package_bzl_content(
            forward_flutter_providers = forward,
            ctx = providers_ctx,
        )
        asserts.true(env, "@rules_dart//dart:providers.bzl" in content, content)
        asserts.true(env, "DartTestRunnerSnapshotInfo" in content, content)
        asserts.true(env, "dart/private" not in content, content)
        sh_content = make_flutter_test_package_bzl_content(
            forward_flutter_providers = forward,
            ctx = providers_ctx,
            suite_host = True,
        )
        asserts.true(env, "runner_info = ctx.attr.runner[DartTestRunnerInfo]" in sh_content, sh_content)
        asserts.true(env, "dart/private" not in sh_content, sh_content)
    return unittest.end(env)

def _generated_repo_loads_test_impl(ctx):
    """Asserts generated external-repository BUILD templates emit internal/public loads without private."""
    env = unittest.begin(ctx)
    scc_build = make_scc_merged_spoke_build_content("hub__scc__a__b", ["a", "b"], [])
    asserts.true(env, "@rules_flutter//flutter/internal:utils.bzl" in scc_build, scc_build)
    asserts.true(env, "flutter/private:" not in scc_build, scc_build)

    apple_base = apple_plugin_targets("p", ["ios/Classes"], [], "ios")
    local_rendered = struct(
        ok = True,
        labels = [":p_apple_ios__local"],
        text = 'flutter_apple_plugin_objc_library(\n    name = "p_apple_ios__local",\n)\n',
    )
    apple_patched = with_apple_local_targets(apple_base, "p", "ios", local_rendered)
    asserts.true(env, "@rules_flutter//flutter:macos.bzl" in apple_patched, apple_patched)
    asserts.true(env, "flutter/private:" not in apple_patched, apple_patched)
    return unittest.end(env)

_android_facade_test = unittest.make(_android_facade_test_impl)
_apple_facades_test = unittest.make(_apple_facades_test_impl)
_extensions_facade_test = unittest.make(_extensions_facade_test_impl)
_toolchain_facade_test = unittest.make(_toolchain_facade_test_impl)
_utils_and_repositories_facade_test = unittest.make(_utils_and_repositories_facade_test_impl)
_providers_facade_test = unittest.make(_providers_facade_test_impl)
_generated_test_package_loads_test = unittest.make(_generated_test_package_loads_test_impl)
_generated_repo_loads_test = unittest.make(_generated_repo_loads_test_impl)

def facade_reexports_test_suite(name):
    """Defines the facade re-export tests.

    Args:
      name: The `test_suite` target name.
    """
    small_unittest_suite(
        name,
        _android_facade_test,
        _apple_facades_test,
        _extensions_facade_test,
        _toolchain_facade_test,
        _utils_and_repositories_facade_test,
        _providers_facade_test,
        _generated_test_package_loads_test,
        _generated_repo_loads_test,
    )
