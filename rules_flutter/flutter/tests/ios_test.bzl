"""Unit and analysis tests for iOS application validation and bundling."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:build_test.bzl", "build_test")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_apple//apple:ios.bzl", "ios_framework")
load("@rules_apple//apple:providers.bzl", "AppleFrameworkImportInfo", "AppleResourceInfo")
load("@rules_apple//apple:versioning.bzl", "apple_bundle_version")
load("@rules_apple//apple:xcarchive.bzl", "xcarchive")

# buildifier: disable=bzl-visibility
load("@rules_apple//apple/internal:providers.bzl", "AppleDsymBundleInfo")
load("@rules_cc//cc:objc_library.bzl", "objc_library")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load(
    "//flutter:ios.bzl",
    "flutter_apple_plugin_library",
    "flutter_ios_app",
    "flutter_ios_engine",
    "flutter_ios_framework_gen",
    "flutter_ios_registrant_gen",
    "flutter_ios_runner_lib_gen",
    "flutter_ios_xcframeworks",
)
load("//flutter:providers.bzl", "FlutterApplePluginInfo")
load("//flutter/private:flutter_apple_plugins_aggregator.bzl", "flutter_apple_plugins_aggregator")
load("//flutter/private:flutter_ios_application.bzl", "flutter_ios_framework", "flutter_ios_native_frameworks")
load("//flutter/private:flutter_ios_xcframework.bzl", "validate_xcframework_application")
load("//flutter/private:ios_entitlements.bzl", "resolve_ios_entitlements")
load(
    ":apple_bundling.bzl",
    "apple_plugin_fixtures",
    "debug_outputs_under_target_dir_test",
    "fake_application",
    "ios_apple_plugin_analysis_tests",
    "macho_verify_probe",
)

visibility(["//flutter/tests/..."])

def _ios_device_transition_impl(_settings, _attr):
    return {
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
    }

_ios_device_transition = transition(
    implementation = _ios_device_transition_impl,
    inputs = [],
    outputs = [
        "//command_line_option:compilation_mode",
        "//command_line_option:platforms",
    ],
)

def _platform_target_impl(ctx):
    files = []
    for t in ctx.attr.targets:
        files.append(t[DefaultInfo].files)
    return [DefaultInfo(files = depset(transitive = files))]

_ios_device_targets = rule(
    implementation = _platform_target_impl,
    attrs = {
        "targets": attr.label_list(cfg = _ios_device_transition, mandatory = True),
    },
)

_dbg_transition = transition(
    implementation = lambda _settings, _attr: {"//command_line_option:compilation_mode": "dbg"},
    inputs = [],
    outputs = ["//command_line_option:compilation_mode"],
)

# An app for a device is a debug one only when `-c dbg` asks for it.
_dbg_targets = rule(
    implementation = _platform_target_impl,
    attrs = {"targets": attr.label_list(cfg = _dbg_transition, mandatory = True)},
)

def _simulator_fastbuild_refused_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(
        env,
        "The iOS simulator runs debug builds only, and this is a fastbuild build.",
    )
    return analysistest.end(env)

_simulator_fastbuild_refused_test = analysistest.make(
    _simulator_fastbuild_refused_impl,
    expect_failure = True,
    config_settings = {
        "//command_line_option:compilation_mode": "fastbuild",
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_x64")),
        str(Label("//flutter:fastbuild_mode")): "release",
        str(Label("//flutter:profile")): False,
    },
)

_DISCOVERED = "ios/Runner/Runner.entitlements"

def _resolve_test_impl(ctx):
    env = unittest.begin(ctx)

    # Said nothing: the app ships what `flutter create` and Xcode left on disk.
    asserts.equals(
        env,
        _DISCOVERED,
        resolve_ios_entitlements(None, discovered = _DISCOVERED),
        "an unset attribute ships the discovered file",
    )

    # Said nothing, and there is nothing: a capability-less app, which is the
    # common iOS case and not an error.
    asserts.equals(
        env,
        None,
        resolve_ios_entitlements(None, discovered = None),
        "an app with no entitlements file ships none",
    )

    # Said "none": the device build whose profile cannot grant what the file
    # asks for. The file stays on disk for the targets that can use it.
    asserts.equals(
        env,
        None,
        resolve_ios_entitlements(False, discovered = _DISCOVERED),
        "False ships none although the file exists",
    )

    # Named one: an override beats both discovery and its absence.
    asserts.equals(
        env,
        "//other:entitlements",
        resolve_ios_entitlements("//other:entitlements", discovered = _DISCOVERED),
        "an explicit label wins over the discovered file",
    )
    asserts.equals(
        env,
        "//other:entitlements",
        resolve_ios_entitlements("//other:entitlements", discovered = None),
        "an explicit label is used when there is nothing to discover",
    )

    return unittest.end(env)

_resolve_test = unittest.make(_resolve_test_impl)

def _ios_framework_import_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)

    asserts.true(
        env,
        AppleFrameworkImportInfo in tut,
        "Expected AppleFrameworkImportInfo on %s" % tut.label,
    )
    asserts.true(
        env,
        CcInfo in tut,
        "Expected CcInfo on %s" % tut.label,
    )

    fw_imports = [
        f.short_path
        for f in tut[AppleFrameworkImportInfo].framework_imports.to_list()
    ]
    expected_prefix = ctx.attr.expected_framework_dir + "/App.framework/"
    asserts.true(
        env,
        any([p.endswith(expected_prefix + "App") for p in fw_imports]),
        "Expected %sApp in AppleFrameworkImportInfo.framework_imports, got: %s" % (expected_prefix, fw_imports),
    )
    asserts.true(
        env,
        any([p.endswith(expected_prefix + "Info.plist") for p in fw_imports]),
        "Expected %sInfo.plist in AppleFrameworkImportInfo.framework_imports, got: %s" % (expected_prefix, fw_imports),
    )

    linked_dylibs = [
        (lib.resolved_symlink_dynamic_library or lib.dynamic_library).short_path
        for li in tut[CcInfo].linking_context.linker_inputs.to_list()
        for lib in li.libraries
        if lib.dynamic_library != None
    ]
    if ctx.attr.expect_linked:
        asserts.true(
            env,
            any([p.endswith(expected_prefix + "App") for p in linked_dylibs]),
            "Expected release %sApp to be linked via CcInfo, got: %s" % (expected_prefix, linked_dylibs),
        )
    else:
        asserts.equals(
            env,
            [],
            linked_dylibs,
            "Expected debug App.framework to be bundle_only (not linked), got: %s" % linked_dylibs,
        )

    actions = analysistest.target_actions(env)
    action_mnemonics = [a.mnemonic for a in actions]
    asserts.true(env, "CppModuleMap" in action_mnemonics)
    if ctx.attr.expect_linked:
        # A linked dynamic library is staged under `_solib_*`. The action is
        # matched by that output, not by mnemonic: native `cc_common` (Bazel 9)
        # calls it `SolibSymlink`, the Starlark one (Bazel 10) `Symlink`.
        solib_inputs = [
            f.basename
            for a in actions
            if any([o.short_path.startswith("_solib_") for o in a.outputs.to_list()])
            for f in a.inputs.to_list()
        ]
        asserts.true(
            env,
            "App" in solib_inputs,
            "Expected an action staging App under _solib_*, got inputs %s; mnemonics %s" % (solib_inputs, action_mnemonics),
        )

    return analysistest.end(env)

def _fake_xcode_config_impl(ctx):
    # The SDK and minimum versions are fixed, so the analyses read the same
    # numbers on every host. The Xcode version is the host's own when it has
    # one: on a macOS host rules_swift's Swift toolchain selects its system
    # modules on the exact Xcode version, with no default, so a made-up
    # version matches none of them. A host without Xcode reports none.
    host_version = ctx.attr._host_xcodes[apple_common.XcodeVersionConfig].xcode_version()
    xcode_version = str(host_version) if host_version else "16.0"
    return [
        apple_common.XcodeVersionConfig(
            ios_sdk_version = "18.0",
            ios_minimum_os_version = "15.0",
            visionos_sdk_version = "2.0",
            visionos_minimum_os_version = "1.0",
            watchos_sdk_version = "11.0",
            watchos_minimum_os_version = "9.0",
            tvos_sdk_version = "18.0",
            tvos_minimum_os_version = "15.0",
            macos_sdk_version = "15.0",
            macos_minimum_os_version = "13.0",
            xcode_version = xcode_version,
            availability = "UNKNOWN",
            xcode_version_flag = xcode_version,
            include_xcode_execution_info = False,
        ),
    ]

_fake_xcode_config = rule(
    implementation = _fake_xcode_config_impl,
    attrs = {
        "_host_xcodes": attr.label(
            default = "@bazel_tools//tools/cpp:host_xcodes",
            providers = [apple_common.XcodeVersionConfig],
        ),
    },
)

_ios_framework_import_release_test = analysistest.make(
    _ios_framework_import_test_impl,
    attrs = {
        "expect_linked": attr.bool(default = True),
        "expected_framework_dir": attr.string(mandatory = True),
    },
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter:profile")): False,
    },
)

_ios_framework_import_debug_test = analysistest.make(
    _ios_framework_import_test_impl,
    attrs = {
        "expect_linked": attr.bool(default = False),
        "expected_framework_dir": attr.string(mandatory = True),
    },
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter:profile")): False,
    },
)

def _ios_macro_surface_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, ctx.attr.expected_kinds, ctx.attr.actual_kinds)
    asserts.equals(env, ctx.attr.expected_app_deps, ctx.attr.actual_app_deps)
    asserts.equals(env, [], ctx.attr.visibility_problems, "internal targets must be private and manual")
    return unittest.end(env)

_ios_macro_surface_test = unittest.make(
    _ios_macro_surface_test_impl,
    attrs = {
        "actual_app_deps": attr.string_list(mandatory = True),
        "actual_kinds": attr.string_dict(mandatory = True),
        "expected_app_deps": attr.string_list(mandatory = True),
        "expected_kinds": attr.string_dict(mandatory = True),
        "visibility_problems": attr.string_list(mandatory = True),
    },
)

def _ios_xcframework_surface_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, ctx.attr.expected_kinds, ctx.attr.actual_kinds)
    asserts.equals(env, ctx.attr.expected_application, ctx.attr.actual_application)
    asserts.equals(
        env,
        ctx.attr.expected_engine,
        ctx.attr.actual_engine,
        "the slices are release AOT code in every configuration, so the engine must be the release one, not a select",
    )
    asserts.equals(env, [], ctx.attr.visibility_problems, "internal targets must be private and manual")
    return unittest.end(env)

_ios_xcframework_surface_test = unittest.make(
    _ios_xcframework_surface_test_impl,
    attrs = {
        "actual_application": attr.string(mandatory = True),
        "actual_engine": attr.string(mandatory = True),
        "actual_kinds": attr.string_dict(mandatory = True),
        "expected_application": attr.string(mandatory = True),
        "expected_engine": attr.string(mandatory = True),
        "expected_kinds": attr.string_dict(mandatory = True),
        "visibility_problems": attr.string_list(mandatory = True),
    },
)

def _xcframework_application_probe_impl(ctx):
    validate_xcframework_application(ctx.attr.application)
    return [DefaultInfo()]

_xcframework_application_probe = rule(
    implementation = _xcframework_application_probe_impl,
    attrs = {
        "application": attr.label(
            doc = "The application to validate; missing means the macro must refuse it.",
        ),
    },
    doc = "Runs the add-to-app macro's application validation for an analysis test.",
)

def _xcframework_missing_application_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "application is required")
    return analysistest.end(env)

_xcframework_missing_application_test = analysistest.make(
    _xcframework_missing_application_impl,
    expect_failure = True,
)

# For a fake application that a framework of either mode takes.
_DEBUG_BUILD = select({
    "//flutter:debug": True,
    "//conditions:default": False,
})

# -- Bundling ------------------------------------------------------------------

def _default_macro_kinds(fg_name, eng_name, reg_name, rl_name, pl_name, app_name):
    """The targets the default rules_apple macro surface creates.

    Args:
      fg_name: The public framework-gen target name.
      eng_name: The public engine target name.
      reg_name: The public registrant target name.
      rl_name: The public runner-library target name.
      pl_name: The public plugin-library target name.
      app_name: The app target name.

    Returns:
      A target name to rule kind dictionary.
    """
    return {
        "__%s_intermediates" % fg_name: "flutter_ios_application",
        "__%s_framework" % fg_name: "flutter_ios_framework",
        "__%s_dsyms" % fg_name: "filegroup",
        "__%s_dsym_dep" % fg_name: "flutter_ios_dsym_dep",
        fg_name: "apple_dynamic_framework_import",
        eng_name: "apple_dynamic_xcframework_import",
        reg_name: "flutter_ios_registrant",
        "_%s__engine_dsym_dep" % rl_name: "flutter_ios_dsym_dep",
        "_%s__apple_plugins_aggregator" % rl_name: "flutter_apple_plugins_aggregator",
        rl_name: "swift_library",
        pl_name: "swift_library",
        "__%s_registrant" % app_name: "flutter_ios_registrant",
        "__%s_intermediates" % app_name: "flutter_ios_application",
        "__%s_app_framework" % app_name: "flutter_ios_framework",
        "__%s_app_dsyms" % app_name: "filegroup",
        "__%s_app_dsym_dep" % app_name: "flutter_ios_dsym_dep",
        "__%s_split_debug_assets" % app_name: "filegroup",
        "__%s_split_debug_assets_group" % app_name: "apple_resource_group",
        "__%s_app_bundle" % app_name: "apple_dynamic_framework_import",
        "__%s_engine" % app_name: "apple_dynamic_xcframework_import",
        "__%s_native_frameworks" % app_name: "flutter_ios_native_frameworks",
        "__%s_hook_frameworks" % app_name: "filegroup",
        "__%s_hook_frameworks_group" % app_name: "apple_resource_group",
        "__%s_privacy_manifests" % app_name: "flutter_ios_privacy_manifests",
        "__%s_engine_dsym_dep" % app_name: "flutter_ios_dsym_dep",
        "__%s_apple_plugins" % app_name: "flutter_apple_plugins_aggregator",
        "__%s_runner" % app_name: "swift_library",
        app_name + "_version": "flutter_apple_bundle_version",
        "__%s_info_plist" % app_name: "flutter_apple_plist_values_internal",
        "__%s_info_plist_version" % app_name: "flutter_apple_info_plist_version",
        "__%s_device_capabilities" % app_name: "_write_file",
        "__%s_info_plist_device" % app_name: "flutter_plist_merge",
        "__%s_info_plist_base" % app_name: "alias",
        "__%s_info_plist_dev" % app_name: "flutter_plist_merge",
        app_name: "ios_application",
        app_name + "_symbols": "flutter_apple_symbols",
    }

def _runner_provided_plugins_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    info = tut[FlutterApplePluginInfo]
    files = tut[DefaultInfo].files.to_list()
    if ctx.attr.expect_library:
        asserts.equals(env, ("AVFoundation",), info.sdk_frameworks, "the plugin library's SDK frameworks are linked")
        asserts.true(env, len(files) > 0, "the plugin library's outputs are part of the aggregate")
    else:
        asserts.equals(env, (), info.sdk_frameworks, "a runner-provided plugin links none of its SDK frameworks")
        asserts.equals(env, [], files, "a runner-provided plugin's library is neither built nor linked")
    return analysistest.end(env)

# The fixture's plugin library is iOS-only: the tests analyse it for an iOS
# device off a Mac, as the Apple plugin fixtures of `apple_bundling.bzl` do.
_IOS_PLUGIN_SETTINGS = {
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
    "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
    "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
    str(Label("//flutter:profile")): False,
}

_runner_provided_plugins_test = analysistest.make(
    _runner_provided_plugins_test_impl,
    attrs = {"expect_library": attr.bool()},
    config_settings = _IOS_PLUGIN_SETTINGS,
)

def _runner_provided_plugins_unknown_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "runner_provided_plugins names not_a_plugin, which is no ios plugin library of the application")
    return analysistest.end(env)

_runner_provided_plugins_unknown_test = analysistest.make(
    _runner_provided_plugins_unknown_test_impl,
    expect_failure = True,
    config_settings = _IOS_PLUGIN_SETTINGS,
)

def _bundling_tests(name):
    """Declare the bundling fixtures and the tests over them.

    Args:
      name: Prefix for every target declared here.

    Returns:
      The test target names.
    """

    for app in ["_fake_app", "_fake_app_other"]:
        fake_application(
            name = name + app,
            debug = True,
            tags = ["manual"],
        )
        flutter_ios_framework(
            name = name + app + "_framework",
            application = name + app,
            tags = ["manual"],
        )

    # Release-mode fixture with a synthetic Mach-O AOT dylib and native dylib,
    # transitioned to //flutter/platforms:ios_arm64 so `FlutterIOSRetagDylib`
    # and `FlutterIOSNativeAssetFramework` run via `macho_edit.dart` on both
    # Linux and macOS hosts.
    fake_application(
        name = name + "_fake_release_app",
        debug = False,
        macho_aot = True,
        native_libs = ["libfoo.dylib", "libbar.dylib"],
        tags = ["manual"],
    )
    flutter_ios_framework(
        name = name + "_fake_release_app_framework",
        application = name + "_fake_release_app",
        tags = ["manual"],
    )
    flutter_ios_native_frameworks(
        name = name + "_fake_release_app_native_frameworks",
        application = name + "_fake_release_app",
        tags = ["manual"],
    )

    # A mixed Swift and Objective-C plugin: its public target is the merge
    # rule that carries `FlutterApplePluginInfo`, which `fake_application`
    # reads. A pure-Swift plugin is a plain `swift_library` and carries none.
    write_file(
        name = name + "_sample_ios_plugin_swift",
        out = name + "_SampleIosPlugin.swift",
        content = ["import Flutter", "public class SampleIosPlugin {}"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_sample_ios_plugin_objc",
        out = name + "_SampleIosPluginObjc.m",
        content = ["int sample_ios_plugin_symbol(void) { return 0; }"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_sample_ios_plugin_header",
        out = name + "_SampleIosPlugin.h",
        content = ["#pragma once"],
        tags = ["manual"],
    )
    flutter_apple_plugin_library(
        name = name + "_sample_ios_plugin_lib",
        srcs = [
            ":" + name + "_SampleIosPlugin.swift",
            ":" + name + "_SampleIosPluginObjc.m",
            ":" + name + "_SampleIosPlugin.h",
        ],
        module_name = "sample_ios_plugin",
        platform = "ios",
        sdk_frameworks = ["AVFoundation"],
        sdk_dylibs = ["sqlite3"],
        tags = ["manual"],
    )
    fake_application(
        name = name + "_fake_e2e_ios_app",
        debug = False,
        macho_aot = True,
        native_libs = ["libfoo.dylib", "libbar.dylib"],
        apple_plugin_libraries = [":" + name + "_sample_ios_plugin_lib"],
        tags = ["manual"],
    )

    # The app's own App.framework and native frameworks build off a Mac; its
    # rules_apple bundle does not, so the probes below read only those two.
    flutter_ios_app(
        name = name + "_e2e_ios_app",
        application = ":" + name + "_fake_release_app",
        bundle_id = "com.example.e2e.ios",
        minimum_os_version = "15.4",
        srcs = [
            "@rules_flutter//flutter/private/runners/ios:AppDelegate.swift",
            "@rules_flutter//flutter/private/runners/ios:SceneDelegate.swift",
        ],
        info_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist",
        entitlements = False,
        app_icons = [],
        tags = ["manual"],
    )

    _fake_xcode_config(
        name = name + "_fake_xcode_config",
        tags = ["manual"],
    )

    # Add-to-app xcframeworks macro surface: every target the public macro
    # creates, and the application it was built over. The target itself is not
    # analyzed here because its slices need a Darwin host; the analysis tests
    # below the bundling fixtures cover the framework rule it composes.
    before_xcframework = native.existing_rules().keys()
    xcframework_name = name + "_ios_xcframeworks"
    flutter_ios_xcframeworks(
        name = xcframework_name,
        application = ":" + name + "_fake_release_app",
        tags = ["manual"],
    )
    after_xcframework = native.existing_rules()
    created_xcframework = {
        k: after_xcframework[k]["kind"]
        for k in after_xcframework
        if k not in before_xcframework
    }
    xcframework_visibility_problems = []
    for k in created_xcframework:
        if k == xcframework_name:
            continue
        rule = after_xcframework[k]
        visibility = [str(v) for v in rule.get("visibility") or []]
        if not [v for v in visibility if v.endswith("//visibility:private")]:
            xcframework_visibility_problems.append("%s is not private (visibility %s)" % (k, visibility))
        if "manual" not in (rule.get("tags") or []):
            xcframework_visibility_problems.append("%s is not tagged manual" % k)
    _ios_xcframework_surface_test(
        name = name + "_ios_xcframeworks_surface",
        actual_application = str(after_xcframework[xcframework_name]["application"]),
        actual_engine = str(after_xcframework[xcframework_name]["engine"]),
        actual_kinds = created_xcframework,
        expected_application = ":" + name + "_fake_release_app",
        expected_engine = str(Label("@flutter_ios_engine//:Flutter_xcframework")),
        expected_kinds = {
            xcframework_name: "flutter_ios_xcframework",
            "__%s_device_app_framework" % xcframework_name: "flutter_ios_framework",
            "__%s_sim_arm64_app_framework" % xcframework_name: "flutter_ios_framework",
            "__%s_sim_x64_app_framework" % xcframework_name: "flutter_ios_framework",
            "__%s_registrant" % xcframework_name: "flutter_ios_registrant",
            "__%s_engine" % xcframework_name: "apple_dynamic_xcframework_import",
            "__%s_plugins" % xcframework_name: "flutter_apple_plugins_aggregator",
            "__%s_registrant_lib" % xcframework_name: "swift_library",
            "__%s_registrant_binary" % xcframework_name: "cc_binary",
        },
        visibility_problems = xcframework_visibility_problems,
    )
    _xcframework_application_probe(
        name = name + "_xcframework_application_probe",
        tags = ["manual"],
    )
    _xcframework_missing_application_test(
        name = name + "_xcframework_missing_application",
        target_under_test = ":" + name + "_xcframework_application_probe",
    )

    # Default backend (`rules_apple`) macro surface fixtures: verify target
    # names, rule kinds, and release App.framework linking.
    fake_application(
        name = name + "_fake_mode_app",
        debug = _DEBUG_BUILD,
        tags = ["manual"],
    )
    before_default = native.existing_rules().keys()
    fg_name = name + "_default_framework_gen"
    eng_name = name + "_default_engine"
    reg_name = name + "_default_registrant"
    rl_name = name + "_default_runner_lib"
    pl_name = name + "_default_ios_plugin_lib"
    app_name = name + "_default_ios_app"

    flutter_ios_framework_gen(
        name = fg_name,
        application = ":" + name + "_fake_mode_app",
        tags = ["manual"],
    )
    flutter_ios_engine(
        name = eng_name,
        tags = ["manual"],
    )
    flutter_ios_registrant_gen(
        name = reg_name,
        application = ":" + name + "_fake_mode_app",
        tags = ["manual"],
    )
    flutter_ios_runner_lib_gen(
        name = rl_name,
        registrant = ":" + reg_name,
        engine = ":" + eng_name,
        application = ":" + name + "_fake_mode_app",
        tags = ["manual"],
    )
    flutter_apple_plugin_library(
        name = pl_name,
        srcs = [":" + name + "_SampleIosPlugin.swift"],
        module_name = "default_ios_plugin",
        platform = "ios",
        tags = ["manual"],
    )
    flutter_ios_app(
        name = app_name,
        application = ":" + name + "_fake_mode_app",
        bundle_id = "com.example.default.ios",
        srcs = [
            "@rules_flutter//flutter/private/runners/ios:AppDelegate.swift",
            "@rules_flutter//flutter/private/runners/ios:SceneDelegate.swift",
        ],
        info_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist",
        launch_storyboard = "@rules_flutter//flutter/private/runners/ios:Base.lproj/LaunchScreen.storyboard",
        app_icons = [],
        entitlements = False,
        tags = ["manual"],
    )
    after_default = native.existing_rules()
    created_default = {
        k: after_default[k]["kind"]
        for k in after_default
        if k not in before_default
    }
    expected_default_kinds = _default_macro_kinds(fg_name, eng_name, reg_name, rl_name, pl_name, app_name)
    public_names = [fg_name, eng_name, reg_name, rl_name, pl_name, app_name, app_name + "_version", app_name + "_symbols"]
    default_visibility_problems = []
    for k in created_default:
        rule = after_default[k]
        visibility = [str(v) for v in rule.get("visibility") or []]
        if k in public_names:
            if k == app_name + "_version" and not [v for v in visibility if v.endswith("//visibility:public")]:
                default_visibility_problems.append("%s is not public (visibility %s)" % (k, visibility))
        else:
            if not [v for v in visibility if v.endswith("//visibility:private")]:
                default_visibility_problems.append("%s is not private (visibility %s)" % (k, visibility))
            if "manual" not in (rule.get("tags") or []):
                default_visibility_problems.append("%s is not tagged manual" % k)
    _ios_macro_surface_test(
        name = name + "_default_macro_surface",
        actual_kinds = created_default,
        expected_kinds = expected_default_kinds,
        actual_app_deps = [str(d) for d in after_default[app_name]["deps"]],
        expected_app_deps = [
            ":__%s_runner" % app_name,
            ":__%s_app_bundle" % app_name,
            ":__%s_native_frameworks" % app_name,
        ],
        visibility_problems = default_visibility_problems,
    )

    _ios_framework_import_release_test(
        name = name + "_framework_gen_links_release",
        target_under_test = ":" + fg_name,
        expected_framework_dir = "__%s_framework" % fg_name,
    )
    _ios_framework_import_debug_test(
        name = name + "_framework_gen_bundle_only_debug",
        target_under_test = ":" + fg_name,
        expected_framework_dir = "__%s_framework" % fg_name,
    )
    _ios_framework_import_release_test(
        name = name + "_app_bundle_links_release",
        target_under_test = ":__%s_app_bundle" % app_name,
        expected_framework_dir = "__%s_app_framework" % app_name,
    )
    _ios_framework_import_debug_test(
        name = name + "_app_bundle_bundle_only_debug",
        target_under_test = ":__%s_app_bundle" % app_name,
        expected_framework_dir = "__%s_app_framework" % app_name,
    )

    macho_verify_probe(
        name = name + "_fake_app_framework_verify",
        target = ":" + name + "_fake_app_framework",
        expected_substrings = [
            "__TEXT",
            "__LINKEDIT",
            "LC_ID_DYLIB",
            "@rpath/App.framework/App",
            "LC_UUID",
            "LC_BUILD_VERSION",
            "LC_SYMTAB",
            "LC_DYSYMTAB",
            "NOUNDEFS",
            "DYLDLINK",
            "TWOLEVEL",
        ],
        tags = ["manual"],
    )

    macho_verify_probe(
        name = name + "_e2e_ios_app_framework_verify",
        target = ":__" + name + "_e2e_ios_app_app_framework",
        expected_substrings = [
            "@rpath/App.framework/App",
            "minos 15.4",
        ],
        tags = ["manual"],
    )

    macho_verify_probe(
        name = name + "_e2e_ios_app_native_framework_verify",
        target = ":__" + name + "_e2e_ios_app_native_frameworks",
        binary_relpath = "foo.framework/foo",
        expected_substrings = [
            "@rpath/foo.framework/foo",
            "minos 15.4",
        ],
        tags = ["manual"],
    )

    fake_application(
        name = name + "_fake_fat_ios_app",
        debug = False,
        macho_aot = True,
        fat_macho = True,
        native_libs = ["libfatplugin.dylib"],
        tags = ["manual"],
    )
    flutter_ios_framework(
        name = name + "_fake_fat_ios_app_framework",
        application = ":" + name + "_fake_fat_ios_app",
        minimum_os_version = "16.2",
        tags = ["manual"],
    )
    flutter_ios_native_frameworks(
        name = name + "_fake_fat_ios_app_native_frameworks",
        application = ":" + name + "_fake_fat_ios_app",
        minimum_os_version = "16.2",
        tags = ["manual"],
    )
    macho_verify_probe(
        name = name + "_fake_fat_ios_app_framework_verify",
        target = ":" + name + "_fake_fat_ios_app_framework",
        expected_substrings = [
            "@rpath/App.framework/App",
            "minos 16.2",
        ],
        tags = ["manual"],
    )
    macho_verify_probe(
        name = name + "_fake_fat_ios_app_native_framework_verify",
        target = ":" + name + "_fake_fat_ios_app_native_frameworks",
        binary_relpath = "fatplugin.framework/fatplugin",
        expected_substrings = [
            "@rpath/fatplugin.framework/fatplugin",
            "minos 16.2",
        ],
        tags = ["manual"],
    )

    fake_application(
        name = name + "_fake_non_macho_ios_app",
        debug = True,
        macho_aot = False,
        native_libs = ["libnonmacho.dylib"],
        tags = ["manual"],
    )
    flutter_ios_native_frameworks(
        name = name + "_fake_non_macho_ios_native_frameworks",
        application = ":" + name + "_fake_non_macho_ios_app",
        allow_non_macho = ["libnonmacho.dylib"],
        tags = ["manual"],
    )

    _ios_device_targets(
        name = name + "_release_device_targets",
        targets = [
            name + "_fake_release_app_framework",
            name + "_fake_release_app_native_frameworks",
            name + "_e2e_ios_app_framework_verify",
            name + "_e2e_ios_app_native_framework_verify",
            name + "_fake_fat_ios_app_framework_verify",
            name + "_fake_fat_ios_app_native_framework_verify",
            name + "_fake_non_macho_ios_native_frameworks",
        ],
        tags = ["manual"],
    )

    debug_outputs_under_target_dir_test(
        name = name + "_framework_outputs_under_target_dir",
        target_under_test = name + "_fake_app_framework",
    )

    _simulator_fastbuild_refused_test(
        name = name + "_simulator_fastbuild_refused",
        target_under_test = name + "_fake_release_app_framework",
    )

    # Two different apps in one package, built together: any output the two
    # declare under one name conflicts. A pair built from the same application
    # would not — Bazel shares identical actions.
    _dbg_targets(
        name = name + "_debug_targets",
        targets = [
            name + "_fake_app_framework",
            name + "_fake_app_framework_verify",
            name + "_fake_app_other_framework",
        ],
        tags = ["manual"],
    )
    build_test(
        name = name + "_two_apps_one_package",
        targets = [
            name + "_debug_targets",
            name + "_release_device_targets",
        ],
    )

    # A plugin whose native code the runner provides itself (its own
    # CocoaPods, issue #32): the aggregator leaves its Apple plugin library
    # out whichever path brought the plugin to the application, so nothing
    # builds or links it; an unknown name fails, listing the valid ones.
    flutter_apple_plugins_aggregator(
        name = name + "_plugins_all",
        application = ":" + name + "_fake_e2e_ios_app",
        platform = "ios",
        tags = ["manual"],
    )
    flutter_apple_plugins_aggregator(
        name = name + "_plugins_runner_provided",
        application = ":" + name + "_fake_e2e_ios_app",
        platform = "ios",
        runner_provided_plugins = [name + "_sample_ios_plugin_lib"],
        tags = ["manual"],
    )
    flutter_apple_plugins_aggregator(
        name = name + "_plugins_runner_provided_unknown",
        application = ":" + name + "_fake_e2e_ios_app",
        platform = "ios",
        runner_provided_plugins = ["not_a_plugin"],
        tags = ["manual"],
    )
    _runner_provided_plugins_test(
        name = name + "_runner_provided_plugins_kept",
        target_under_test = name + "_plugins_all",
        expect_library = True,
    )
    _runner_provided_plugins_test(
        name = name + "_runner_provided_plugins_left_out",
        target_under_test = name + "_plugins_runner_provided",
        expect_library = False,
    )
    _runner_provided_plugins_unknown_test(
        name = name + "_runner_provided_plugins_unknown",
        target_under_test = name + "_plugins_runner_provided_unknown",
    )

    # An excluded plugin (`exclude_plugins`): neither compiled/linked by the
    # aggregator nor registered, and an excluded plugin with registration
    # metadata but no Apple library in the aggregator is no error.
    flutter_apple_plugins_aggregator(
        name = name + "_plugins_excluded",
        application = ":" + name + "_fake_e2e_ios_app",
        platform = "ios",
        exclude_plugins = [name + "_sample_ios_plugin_lib"],
        tags = ["manual"],
    )
    flutter_apple_plugins_aggregator(
        name = name + "_plugins_excluded_no_lib",
        application = ":" + name + "_fake_e2e_ios_app",
        platform = "ios",
        exclude_plugins = ["registration_only_plugin"],
        tags = ["manual"],
    )
    _runner_provided_plugins_test(
        name = name + "_exclude_plugins_left_out",
        target_under_test = name + "_plugins_excluded",
        expect_library = False,
    )
    _runner_provided_plugins_test(
        name = name + "_exclude_plugins_no_lib_ok",
        target_under_test = name + "_plugins_excluded_no_lib",
        expect_library = True,
    )

    # End-to-end on flutter_ios_app: a plugin with both registration metadata
    # and an Apple plugin library, excluded via exclude_plugins, leaves the
    # aggregator empty (neither compiled nor linked) and omits registration.
    fake_application(
        name = name + "_fake_excl_with_lib_app",
        debug = False,
        macho_aot = True,
        plugin_name = "sample_plugin",
        plugin_class = "SamplePlugin",
        apple_plugin_libraries = [":" + name + "_sample_ios_plugin_lib"],
        tags = ["manual"],
    )
    excl_with_lib_app = name + "_excl_with_lib_ios_app"
    flutter_ios_app(
        name = excl_with_lib_app,
        application = ":" + name + "_fake_excl_with_lib_app",
        bundle_id = "com.example.excllib.ios",
        srcs = [
            "@rules_flutter//flutter/private/runners/ios:AppDelegate.swift",
            "@rules_flutter//flutter/private/runners/ios:SceneDelegate.swift",
        ],
        info_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist",
        engine = ":" + name + "_fake_ios_xcframework",
        exclude_plugins = ["sample_plugin"],
        tags = ["manual"],
    )
    _runner_provided_plugins_test(
        name = name + "_exclude_plugins_app_aggregator_left_out",
        target_under_test = ":__%s_apple_plugins" % excl_with_lib_app,
        expect_library = False,
    )

    return [
        name + "_ios_xcframeworks_surface",
        name + "_xcframework_missing_application",
        name + "_default_macro_surface",
        name + "_framework_gen_links_release",
        name + "_framework_gen_bundle_only_debug",
        name + "_app_bundle_links_release",
        name + "_app_bundle_bundle_only_debug",
        name + "_framework_outputs_under_target_dir",
        name + "_simulator_fastbuild_refused",
        name + "_two_apps_one_package",
        name + "_runner_provided_plugins_kept",
        name + "_runner_provided_plugins_left_out",
        name + "_runner_provided_plugins_unknown",
        name + "_exclude_plugins_left_out",
        name + "_exclude_plugins_no_lib_ok",
        name + "_exclude_plugins_app_aggregator_left_out",
    ] + _xtool_removed_tests(name)

def _ios_expect_failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    for expected in ctx.attr.expected_substrings:
        asserts.expect_failure(env, expected)
    return analysistest.end(env)

_ios_expect_failure_test = analysistest.make(
    _ios_expect_failure_test_impl,
    expect_failure = True,
    attrs = {
        "expected_substrings": attr.string_list(mandatory = True),
    },
)

_XTOOL_REMOVED = "the xtool backend was removed in rules_flutter 1.0.0"

_xtool_flag_refused_test = analysistest.make(
    _ios_expect_failure_test_impl,
    expect_failure = True,
    attrs = {
        "expected_substrings": attr.string_list(mandatory = True),
    },
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter:profile")): False,
        str(Label("//flutter/settings:apple_backend")): "xtool",
    },
)

def _xtool_removed_tests(name):
    """Declare the apps that ask for the removed xtool backend and the tests over them.

    Args:
      name: Prefix for every target declared here.

    Returns:
      The test target names.
    """
    runtime_srcs = [
        "@rules_flutter//flutter/private/runners/ios:AppDelegate.swift",
        "@rules_flutter//flutter/private/runners/ios:SceneDelegate.swift",
    ]
    info_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist"

    backend_app = name + "_xtool_backend_ios_app"
    flutter_ios_app(
        name = backend_app,
        application = ":" + name + "_fake_release_app",
        bundle_id = "com.example.xtool.backend",
        srcs = runtime_srcs,
        info_plist = info_plist,
        entitlements = False,
        app_icons = [],
        backend = "xtool",
        tags = ["manual"],
    )
    _ios_expect_failure_test(
        name = name + "_xtool_backend_fails",
        target_under_test = ":" + backend_app,
        expected_substrings = [
            "flutter_ios_app: %s: backend = \"xtool\": %s" % (backend_app, _XTOOL_REMOVED),
            "ai_rules_dart/blob/main/docs/upgrading.md",
        ],
    )

    # A signing attribute only the removed backend read, on a rules_apple
    # app. The app fails before it reads the label, which names no target.
    zsign_app = name + "_zsign_ios_app"
    flutter_ios_app(
        name = zsign_app,
        application = ":" + name + "_fake_release_app",
        bundle_id = "com.example.zsign",
        srcs = runtime_srcs,
        info_plist = info_plist,
        entitlements = False,
        app_icons = [],
        zsign = ":" + name + "_zsign",
        tags = ["manual"],
    )
    _ios_expect_failure_test(
        name = name + "_zsign_fails",
        target_under_test = ":" + zsign_app,
        expected_substrings = [
            "flutter_ios_app: %s: 'zsign': %s" % (zsign_app, _XTOOL_REMOVED),
            "ai_rules_dart/blob/main/docs/upgrading.md",
        ],
    )

    # A build that still sets the flag: the app's App.framework refuses it.
    _xtool_flag_refused_test(
        name = name + "_xtool_flag_fails",
        target_under_test = ":__%s_e2e_ios_app_app_framework" % name,
        expected_substrings = [
            "apple_backend=xtool: " + _XTOOL_REMOVED,
            "ai_rules_dart/blob/main/docs/upgrading.md",
        ],
    )

    return [
        name + "_xtool_backend_fails",
        name + "_zsign_fails",
        name + "_xtool_flag_fails",
    ]

_SKIP = "apple.skip_codesign_simulator_bundles"

def _ios_signing_surface_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, ctx.attr.expected_features, ctx.attr.actual_features)
    asserts.equals(env, ctx.attr.expected_tags, ctx.attr.actual_tags)
    return analysistest.end(env)

_SIGNING_ATTRS = {
    "actual_features": attr.string_list(mandatory = True),
    "actual_tags": attr.string_list(mandatory = True),
    "expected_features": attr.string_list(mandatory = True),
    "expected_tags": attr.string_list(mandatory = True),
}
_ios_signing_surface_test = analysistest.make(_ios_signing_surface_test_impl, attrs = _SIGNING_ATTRS)

_FeaturesInfo = provider(doc = "The features a target enabled in its configuration.", fields = {"features": "The enabled feature names."})

def _features_probe_impl(ctx):
    """Records the features this configuration enabled, selects resolved."""
    return [_FeaturesInfo(features = [f for f in ctx.features if f == _SKIP or f == "caller_feature"])]

_features_probe = rule(
    implementation = _features_probe_impl,
    doc = "Copies an app's `features` select so a test reads the configured result.",
)

def _features_test_impl(ctx):
    env = analysistest.begin(ctx)
    features = sorted(analysistest.target_under_test(env)[_FeaturesInfo].features)
    asserts.equals(env, sorted(ctx.attr.expected_features), features)
    asserts.equals(env, ["manual"], ctx.attr.actual_tags)
    return analysistest.end(env)

_FEATURES_ATTRS = {
    "actual_tags": attr.string_list(default = ["manual"]),
    "expected_features": attr.string_list(mandatory = True),
}
_dbg_features_test = analysistest.make(
    _features_test_impl,
    attrs = _FEATURES_ATTRS,
    config_settings = {"//command_line_option:compilation_mode": "dbg"},
)
_release_features_test = analysistest.make(
    _features_test_impl,
    attrs = _FEATURES_ATTRS,
    config_settings = {"//command_line_option:compilation_mode": "opt"},
)

def _signing_action_test_impl(ctx):
    env = analysistest.begin(ctx)
    signing = [a for a in analysistest.target_actions(env) if a.mnemonic == "ProcessAndSign"]
    asserts.equals(env, 1, len(signing), "expected one ProcessAndSign action")
    scripts = [f for f in signing[0].inputs.to_list() if f.basename.startswith("process-and-sign")]
    asserts.equals(env, ctx.attr.signs, len(scripts) == 1, "signing script inputs: %s" % scripts)
    return analysistest.end(env)

def _signing_config(mode, cpus):
    return {
        "//command_line_option:compilation_mode": mode,
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:ios_multi_cpus": [cpus],
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter:profile")): False,
    }

_signing_action_attrs = {"signs": attr.bool(mandatory = True)}
_sim_dbg_signing_test = analysistest.make(_signing_action_test_impl, attrs = _signing_action_attrs, config_settings = _signing_config("dbg", "sim_arm64"))
_device_opt_signing_test = analysistest.make(_signing_action_test_impl, attrs = _signing_action_attrs, config_settings = _signing_config("opt", "arm64"))
_device_dbg_signing_test = analysistest.make(_signing_action_test_impl, attrs = _signing_action_attrs, config_settings = _signing_config("dbg", "arm64"))

def _sim_codesign_tests(name, runtime_srcs, info_plist):
    """Declares the simulator-codesign default apps and their signing-action tests.

    Args:
      name: Prefix for every target declared here.
      runtime_srcs: The runner sources every app takes.
      info_plist: The runner Info.plist.

    Returns:
      The test target names.
    """
    native.genrule(
        name = name + "_fake_profile",
        outs = [name + "_fake.mobileprovision"],
        cmd = "echo fake > $@",
        tags = ["manual"],
    )
    fake_application(name = name + "_sim_codesign_app", debug = _DEBUG_BUILD, macho_aot = False, tags = ["manual"])
    variants = {
        "default": [],
        "optout": ["-" + _SKIP],
        "listed": [_SKIP],
    }
    for variant, features in variants.items():
        flutter_ios_app(
            name = name + "_sim_" + variant + "_ios_app",
            application = ":" + name + "_sim_codesign_app",
            bundle_id = "com.example.simcodesign." + variant,
            srcs = runtime_srcs,
            info_plist = info_plist,
            entitlements = False,
            app_icons = [],
            features = features,
            provisioning_profile = ":" + name + "_fake_profile",
            tags = ["manual"],
        )
    app = lambda v: ":" + name + "_sim_" + v + "_ios_app"
    _sim_dbg_signing_test(name = name + "_sim_dbg_skips_signing", target_under_test = app("default"), signs = False)
    _sim_dbg_signing_test(name = name + "_sim_dbg_listed_skips_signing", target_under_test = app("listed"), signs = False)
    _sim_dbg_signing_test(name = name + "_sim_dbg_optout_signs", target_under_test = app("optout"), signs = True)
    _device_opt_signing_test(name = name + "_device_opt_signs", target_under_test = app("default"), signs = True)
    _device_dbg_signing_test(name = name + "_device_dbg_signs", target_under_test = app("default"), signs = True)
    after = native.existing_rules()
    _ios_signing_surface_test(
        name = name + "_listed_feature_once",
        target_under_test = ":" + name + "_sim_codesign_app",
        actual_features = after[name + "_sim_listed_ios_app"]["features"],
        actual_tags = after[name + "_sim_listed_ios_app"]["tags"],
        expected_features = [_SKIP],
        expected_tags = ["manual"],
    )
    return [
        name + "_sim_dbg_skips_signing",
        name + "_sim_dbg_listed_skips_signing",
        name + "_sim_dbg_optout_signs",
        name + "_device_opt_signs",
        name + "_device_dbg_signs",
        name + "_listed_feature_once",
    ]

def _signing_tests(name):
    """Declare the signed and unsigned device app fixtures and their tests.

    Args:
      name: Prefix for every target declared here.

    Returns:
      The test target names.
    """
    fake_application(
        name = name + "_signing_app",
        debug = False,
        macho_aot = True,
        tags = ["manual"],
    )
    runtime_srcs = [
        "@rules_flutter//flutter/private/runners/ios:AppDelegate.swift",
        "@rules_flutter//flutter/private/runners/ios:SceneDelegate.swift",
    ]
    info_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist"

    signed = name + "_signed_ios_app"
    flutter_ios_app(
        name = signed,
        application = ":" + name + "_signing_app",
        bundle_id = "com.example.signed.ios",
        srcs = runtime_srcs,
        info_plist = info_plist,
        entitlements = False,
        app_icons = [],
        features = ["caller_feature"],
        tags = ["manual"],
    )

    unsigned = name + "_unsigned_ios_app"
    flutter_ios_app(
        name = unsigned,
        application = ":" + name + "_signing_app",
        bundle_id = "com.example.unsigned.ios",
        srcs = runtime_srcs,
        info_plist = info_plist,
        entitlements = False,
        app_icons = [],
        features = ["caller_feature"],
        signing = False,
        tags = ["manual"],
    )

    after = native.existing_rules()
    _features_probe(name = name + "_signed_features", features = after[signed]["features"], tags = ["manual"])
    _dbg_features_test(
        name = name + "_signed_signing_surface",
        target_under_test = ":" + name + "_signed_features",
        expected_features = [_SKIP, "caller_feature"],
    )
    _release_features_test(
        name = name + "_signed_release_signing_surface",
        target_under_test = ":" + name + "_signed_features",
        actual_tags = after[signed]["tags"],
        expected_features = ["caller_feature"],
    )
    _ios_expect_failure_test(
        name = name + "_unsigned_fails",
        target_under_test = ":" + unsigned,
        expected_substrings = [
            "%s: cannot build this app unsigned" % unsigned,
            "rules_apple requires a 'provisioning_profile' for every device build",
            "it has no unsigned device bundle",
        ],
    )

    return [
        name + "_signed_signing_surface",
        name + "_signed_release_signing_surface",
        name + "_unsigned_fails",
    ] + _sim_codesign_tests(name, runtime_srcs, info_plist)

def _ios_seam_surface_test_impl(ctx):
    env = unittest.begin(ctx)
    for absent in ctx.attr.absent_targets:
        asserts.false(
            env,
            absent in ctx.attr.present_rules,
            "%s must not be declared when the macro does not generate a registrant" % absent,
        )
    asserts.equals(env, ctx.attr.expected_deps, ctx.attr.actual_deps)
    asserts.equals(env, ctx.attr.expected_copts, ctx.attr.actual_copts)
    asserts.equals(env, [], ctx.attr.registrant_srcs, "the runner carries a registrant source")
    return unittest.end(env)

_ios_seam_surface_test = unittest.make(
    _ios_seam_surface_test_impl,
    attrs = {
        "absent_targets": attr.string_list(mandatory = True),
        "actual_copts": attr.string_list(mandatory = True),
        "actual_deps": attr.string_list(mandatory = True),
        "expected_copts": attr.string_list(mandatory = True),
        "expected_deps": attr.string_list(mandatory = True),
        "present_rules": attr.string_list(mandatory = True),
        "registrant_srcs": attr.string_list(mandatory = True),
    },
)

def _registrant_seam_tests(name):
    """Declare the app-supplied-registrant fixtures and the tests over them.

    Args:
      name: Prefix for every target declared here.

    Returns:
      The test target names.
    """
    runtime_srcs = [
        "@rules_flutter//flutter/private/runners/ios:AppDelegate.swift",
        "@rules_flutter//flutter/private/runners/ios:SceneDelegate.swift",
    ]
    info_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist"
    own_header = name + "_own_registrant_h"
    own_source = name + "_own_registrant_m"
    write_file(
        name = own_header,
        out = name + "_AppRegistrant.h",
        content = ["#pragma once"],
        tags = ["manual"],
    )
    write_file(
        name = own_source,
        out = name + "_AppRegistrant.m",
        content = [
            "#import \"" + name + "_AppRegistrant.h\"",
            "void FlutterRegisterPlugins(void) {}",
        ],
        tags = ["manual"],
    )

    conflict = name + "_seam_conflict_ios_app"
    flutter_ios_app(
        name = conflict,
        application = ":" + name + "_fake_release_app",
        bundle_id = "com.example.seam.conflict",
        srcs = runtime_srcs,
        info_plist = info_plist,
        entitlements = False,
        app_icons = [],
        generated_registrant = False,
        exclude_plugins = ["sample_plugin"],
        tags = ["manual"],
    )
    _ios_expect_failure_test(
        name = name + "_seam_conflict_fails",
        target_under_test = ":" + conflict,
        expected_substrings = ["generated_registrant", "exclude_plugins"],
    )

    # The rules_apple bundle only analyses on macOS, so this test reads the
    # targets the macro declared. The ObjC registrant library is declared but
    # never analysed here, which is why this fixture can name the rule the
    # contract describes.
    objc_library(
        name = name + "_own_registrant_lib",
        srcs = [":" + own_source],
        hdrs = [":" + own_header],
        tags = ["manual"],
    )
    apple = name + "_seam_apple_ios_app"
    flutter_ios_app(
        name = apple,
        application = ":" + name + "_fake_release_app",
        bundle_id = "com.example.seam.apple",
        srcs = runtime_srcs,
        info_plist = info_plist,
        entitlements = False,
        app_icons = [],
        generated_registrant = False,
        swift_copts = ["-import-objc-header", "ios/Runner/Bridging-Header.h"],
        additional_deps = [":" + name + "_own_registrant_lib"],
        tags = ["manual"],
    )
    after = native.existing_rules()
    runner = after["__%s_runner" % apple]
    runner_srcs = [str(s) for s in runner["srcs"]]
    _ios_seam_surface_test(
        name = name + "_seam_apple_surface",
        absent_targets = [
            "__%s_registrant" % apple,
        ],
        present_rules = after.keys(),
        actual_deps = [str(d) for d in after[apple]["deps"]],
        expected_deps = [
            ":__%s_runner" % apple,
            ":__%s_app_bundle" % apple,
            ":__%s_native_frameworks" % apple,
            ":" + name + "_own_registrant_lib",
        ],
        actual_copts = [str(c) for c in runner["copts"]],
        expected_copts = ["-import-objc-header", "ios/Runner/Bridging-Header.h"],
        registrant_srcs = [s for s in runner_srcs if s.endswith("_registrant")],
    )

    return [
        name + "_seam_conflict_fails",
        name + "_seam_apple_surface",
    ]

def _version_wiring_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, ctx.attr.expected, ctx.attr.actual)
    return unittest.end(env)

_version_wiring_test = unittest.make(
    _version_wiring_test_impl,
    attrs = {
        "actual": attr.string_dict(mandatory = True),
        "expected": attr.string_dict(mandatory = True),
    },
)

def _version_wiring(app_name, targets):
    """Which version the app, its Info.plist and the extra targets got."""
    rules = native.existing_rules()
    wiring = {
        "app": str(rules[app_name]["version"]),
        "info_plist": str(rules["__%s_info_plist_version" % app_name]["version"]),
    }
    for t in targets:
        wiring[t] = rules[t]["kind"] if t in rules else "none"
        if t.startswith("__") and t in rules:
            wiring[t + "_private"] = "true" if any([str(v).endswith("//visibility:private") for v in rules[t].get("visibility") or []]) else "false"
    return wiring

def _version_tests(name):
    """An explicit `version` wins; a taken `<app>_version` falls back."""
    apple_bundle_version(
        name = name + "_explicit_ios_version",
        build_version = "42",
        short_version_string = "2.5.0",
        tags = ["manual"],
    )
    explicit_app = name + "_explicit_version_ios_app"
    flutter_ios_app(
        name = explicit_app,
        application = ":" + name + "_fake_release_app",
        bundle_id = "com.example.explicit.version",
        version = ":" + name + "_explicit_ios_version",
        srcs = ["@rules_flutter//flutter/private/runners/ios:AppDelegate.swift"],
        info_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist",
        app_icons = [],
        entitlements = False,
        tags = ["manual"],
    )
    _version_wiring_test(
        name = name + "_explicit_version_wins",
        actual = _version_wiring(explicit_app, [explicit_app + "_version"]),
        expected = {
            "app": ":" + name + "_explicit_ios_version",
            "info_plist": ":" + name + "_explicit_ios_version",
            explicit_app + "_version": "none",
        },
    )

    # The package already has `<app>_version`: the app's own is
    # `__<app>_version`, and a warning names both.
    taken_app = name + "_taken_version_ios_app"
    native.filegroup(name = taken_app + "_version", srcs = [], tags = ["manual"])
    flutter_ios_app(
        name = taken_app,
        application = ":" + name + "_fake_release_app",
        bundle_id = "com.example.taken.version",
        srcs = ["@rules_flutter//flutter/private/runners/ios:AppDelegate.swift"],
        info_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist",
        app_icons = [],
        entitlements = False,
        tags = ["manual"],
    )
    _version_wiring_test(
        name = name + "_taken_version_falls_back",
        actual = _version_wiring(taken_app, [taken_app + "_version", "__%s_version" % taken_app]),
        expected = {
            "app": ":__%s_version" % taken_app,
            "info_plist": ":__%s_version" % taken_app,
            taken_app + "_version": "filegroup",
            "__%s_version" % taken_app: "flutter_apple_bundle_version",
            "__%s_version_private" % taken_app: "true",
        },
    )
    return [name + "_explicit_version_wins", name + "_taken_version_falls_back"]

def _ios_framework_analyzes_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    asserts.true(env, DefaultInfo in tut)
    return analysistest.end(env)

_ios_framework_analyzes_test = analysistest.make(
    _ios_framework_analyzes_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
    },
)

def _xcframework_min_os_wiring_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, ctx.attr.expected, ctx.attr.actual)
    return unittest.end(env)

_xcframework_min_os_wiring_test = unittest.make(
    _xcframework_min_os_wiring_test_impl,
    attrs = {
        "actual": attr.string_dict(mandatory = True),
        "expected": attr.string_dict(mandatory = True),
    },
)

def _ios_min_os_comparison_tests(name):
    """Fixtures and analysis tests for `flutter_ios_app` and `flutter_ios_xcframeworks` minimum OS comparison."""
    fake_application(
        name = name + "_min_os_app_set",
        debug = False,
        macho_aot = True,
        minimum_os_version = "16.0",
        tags = ["manual"],
    )
    fake_application(
        name = name + "_min_os_app_unset",
        debug = False,
        macho_aot = True,
        tags = ["manual"],
    )
    common_kwargs = {
        "srcs": [
            "@rules_flutter//flutter/private/runners/ios:AppDelegate.swift",
            "@rules_flutter//flutter/private/runners/ios:SceneDelegate.swift",
        ],
        "info_plist": "@rules_flutter//flutter/private/runners/ios:Info.plist",
        "entitlements": False,
        "app_icons": [],
        "engine": ":" + name + "_fake_ios_xcframework",
        "tags": ["manual"],
    }
    cases = {
        "_min_os_differs": (name + "_min_os_app_set", "15.4"),
        "_min_os_equal": (name + "_min_os_app_set", "16.0"),
        "_min_os_bundle_unset": (name + "_min_os_app_set", None),
        "_min_os_app_unset": (name + "_min_os_app_unset", "15.4"),
    }
    tests = []
    for suffix, (app_target, bundle_min_os) in cases.items():
        app_name = name + suffix + "_ios_app"
        kwargs = dict(common_kwargs)
        if bundle_min_os != None:
            kwargs["minimum_os_version"] = bundle_min_os
        flutter_ios_app(
            name = app_name,
            application = ":" + app_target,
            bundle_id = "com.example.minos" + suffix.replace("_", "."),
            **kwargs
        )
        test_name = name + suffix + "_test"
        _ios_framework_analyzes_test(
            name = test_name,
            target_under_test = ":__%s_app_framework" % app_name,
        )
        tests.append(test_name)

    xcf_cases = {
        "_xcf_min_os_unset": (name + "_min_os_app_set", None, "", "15.0"),
        "_xcf_min_os_equal": (name + "_min_os_app_set", "16.0", "16.0", "16.0"),
        "_xcf_min_os_differs": (name + "_min_os_app_set", "15.4", "15.4", "15.4"),
    }
    for suffix, (app_target, xcf_min_os, expected_fw_min_os, expected_xcf_min_os) in xcf_cases.items():
        xcf_name = name + suffix
        xcf_kwargs = {"tags": ["manual"]}
        if xcf_min_os != None:
            xcf_kwargs["minimum_os_version"] = xcf_min_os
        flutter_ios_xcframeworks(
            name = xcf_name,
            application = ":" + app_target,
            **xcf_kwargs
        )
        rules = native.existing_rules()
        actual_wiring = {
            "xcframework": str(rules[xcf_name]["minimum_os_version"]),
            "device": str(rules["__%s_device_app_framework" % xcf_name]["minimum_os_version"]),
            "sim_arm64": str(rules["__%s_sim_arm64_app_framework" % xcf_name]["minimum_os_version"]),
            "sim_x64": str(rules["__%s_sim_x64_app_framework" % xcf_name]["minimum_os_version"]),
        }
        expected_wiring = {
            "xcframework": expected_xcf_min_os,
            "device": expected_fw_min_os,
            "sim_arm64": expected_fw_min_os,
            "sim_x64": expected_fw_min_os,
        }
        wiring_test = name + suffix + "_wiring_test"
        _xcframework_min_os_wiring_test(
            name = wiring_test,
            actual = actual_wiring,
            expected = expected_wiring,
        )
        tests.append(wiring_test)
        fw_test = name + suffix + "_device_test"
        _ios_framework_analyzes_test(
            name = fw_test,
            target_under_test = ":__%s_device_app_framework" % xcf_name,
        )
        tests.append(fw_test)
    return tests

def ios_test_suite(name):
    """Declares the iOS entitlement and bundling tests.

    Args:
        name: The test_suite name.
    """
    _resolve_test(name = name + "_resolve")
    tests = (
        [name + "_resolve"] +
        _bundling_tests(name) +
        _version_tests(name) +
        _registrant_tests(name) +
        _signing_tests(name) +
        _registrant_seam_tests(name) +
        _ios_min_os_comparison_tests(name) +
        _dsym_tests(name) +
        _ios_privacy_manifest_bundling_tests(name)
    )
    native.test_suite(
        name = name,
        tests = [":" + t for t in tests],
    )

def _dsym_config(generate_dsym, cpus = "arm64"):
    return {
        "//command_line_option:apple_generate_dsym": generate_dsym,
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:ios_multi_cpus": [cpus],
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter:profile")): False,
    }

def _framework_dsym_off_test_impl(ctx):
    """Without `--apple_generate_dsym`, no dSYM or extra strip action runs."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    actions = analysistest.target_actions(env)
    mnemonics = [a.mnemonic for a in actions]
    asserts.false(env, "FlutterIOSAppDsym" in mnemonics, "unexpected dsymutil action when flag is off: %s" % (mnemonics,))
    asserts.false(env, "FlutterIOSAppStrip" in mnemonics, "unexpected split strip action when flag is off: %s" % (mnemonics,))
    retag = [a for a in actions if a.mnemonic == "FlutterIOSRetagDylib"]
    asserts.equals(env, 1, len(retag), "expected one FlutterIOSRetagDylib action")
    if retag:
        asserts.true(env, "--strip-symbols" in retag[0].argv, "expected --strip-symbols in single retag pass")
    asserts.equals(env, [], tut[OutputGroupInfo].dsyms.to_list())
    asserts.equals(env, [], tut[AppleFrameworkImportInfo].dsym_imports.to_list())
    asserts.equals(env, [], tut[AppleDsymBundleInfo].transitive_dsyms.to_list())
    return analysistest.end(env)

def _framework_dsym_on_test_impl(ctx):
    """With `--apple_generate_dsym`, `dsymutil` runs before stripping and reads `aot_object`."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    actions = analysistest.target_actions(env)

    retag = [a for a in actions if a.mnemonic == "FlutterIOSRetagDylib"]
    dsym = [a for a in actions if a.mnemonic == "FlutterIOSAppDsym"]
    strip = [a for a in actions if a.mnemonic == "FlutterIOSAppStrip"]
    asserts.equals(env, 1, len(retag), "expected one FlutterIOSRetagDylib action")
    asserts.equals(env, 1, len(dsym), "expected one FlutterIOSAppDsym action")

    if ctx.attr.expect_strip:
        asserts.equals(env, 1, len(strip), "expected one FlutterIOSAppStrip action after dsymutil")
    else:
        asserts.equals(env, 0, len(strip), "must not strip when aot_strip is False")

    if retag and dsym:
        asserts.false(env, "--strip-symbols" in retag[0].argv, "first retag pass must keep symbols for dsymutil")
        retag_out = retag[0].outputs.to_list()[0]
        dsym_inputs = dsym[0].inputs.to_list()
        dsym_out = dsym[0].outputs.to_list()[0]
        asserts.true(env, retag_out in dsym_inputs, "dsymutil must read unstripped retagged binary")
        asserts.equals(
            env,
            "App",
            retag_out.basename,
            "dsymutil names the dSYM DWARF binary after its input; the retag output must remain named App (got %s)" % retag_out.path,
        )
        asserts.true(
            env,
            any([f.basename.endswith(".o") for f in dsym_inputs]),
            "dsymutil must depend on aot_object .o file, got %s" % ([f.basename for f in dsym_inputs],),
        )
        asserts.equals(env, ["/usr/bin/xcrun", "dsymutil", "-o", dsym_out.path, retag_out.path], dsym[0].argv)
        asserts.true(env, dsym_out.basename == "App.framework.dSYM", "got %s" % dsym_out.basename)
        if strip:
            strip_inputs = strip[0].inputs.to_list()
            strip_out = strip[0].outputs.to_list()[0]
            asserts.true(env, retag_out in strip_inputs, "post-strip must read the unstripped binary")
            asserts.true(env, "--strip-symbols" in strip[0].argv, "post-strip must pass --strip-symbols")
            asserts.equals(env, "App", strip_out.basename, "shipped App binary must be produced by strip pass")
            asserts.true(env, retag_out.path != strip_out.path, "unstripped intermediate must not overwrite the shipped App binary")

    asserts.equals(env, ["App.framework.dSYM"], [f.basename for f in tut[OutputGroupInfo].dsyms.to_list()])
    asserts.equals(env, ["App.framework.dSYM"], [f.basename for f in tut[AppleFrameworkImportInfo].dsym_imports.to_list()])
    asserts.equals(env, ["App.framework.dSYM"], [f.basename for f in tut[AppleDsymBundleInfo].transitive_dsyms.to_list()])
    return analysistest.end(env)

def _native_frameworks_dsym_test_impl(ctx):
    """Checks `flutter_ios_native_frameworks` dSYM generation with flag off vs on."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    dsym_actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterIOSNativeAssetDsym"]
    dsym_basenames = sorted([f.basename for f in tut[OutputGroupInfo].dsyms.to_list()])
    bundle_basenames = sorted([f.basename for f in tut[AppleDsymBundleInfo].transitive_dsyms.to_list()])
    import_basenames = sorted([f.basename for f in tut[AppleFrameworkImportInfo].dsym_imports.to_list()])
    if ctx.attr.expect_dsym:
        asserts.equals(env, len(ctx.attr.expected_dsyms), len(dsym_actions), "expected %d native asset dsymutil action(s)" % len(ctx.attr.expected_dsyms))
        asserts.equals(env, ctx.attr.expected_dsyms, dsym_basenames)
        asserts.equals(env, ctx.attr.expected_dsyms, bundle_basenames)
        asserts.equals(env, ctx.attr.expected_dsyms, import_basenames)
    else:
        asserts.equals(env, 0, len(dsym_actions), "must not run dsymutil")
        asserts.equals(env, [], dsym_basenames)
        asserts.equals(env, [], bundle_basenames)
        asserts.equals(env, [], import_basenames)
    return analysistest.end(env)

def _ios_app_dsyms_test_impl(ctx):
    """Checks `ios_application` exposes Runner, App, Flutter, and dynamic framework dSYMs."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    dsym_group = [f.short_path for f in tut[OutputGroupInfo].dsyms.to_list()]
    bundle_dsyms = [f.basename for f in tut[AppleDsymBundleInfo].transitive_dsyms.to_list()]
    for needle in ["App.framework.dSYM", "Flutter.framework.dSYM", "DynPlugin.framework.dSYM", "foo.framework.dSYM"]:
        asserts.true(
            env,
            any([needle in p for p in dsym_group]),
            "missing %s in OutputGroupInfo.dsyms: %s" % (needle, dsym_group),
        )
        asserts.true(
            env,
            needle in bundle_dsyms,
            "missing %s in AppleDsymBundleInfo.transitive_dsyms: %s" % (needle, bundle_dsyms),
        )
    asserts.true(
        env,
        any([p.endswith(".app.dSYM") or ".app.dSYM/" in p for p in dsym_group]),
        "missing runner .app.dSYM in OutputGroupInfo.dsyms: %s" % (dsym_group,),
    )
    return analysistest.end(env)

def _xcarchive_dsyms_test_impl(ctx):
    """Checks `xcarchive` stages `.dSYM` bundles for Runner, App, Flutter, native & plugin frameworks."""
    env = analysistest.begin(ctx)
    archive_actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "XCArchive"]
    asserts.equals(env, 1, len(archive_actions), "expected one XCArchive action")
    if archive_actions:
        inputs = [f.basename for f in archive_actions[0].inputs.to_list()]
        for needle in ["App.framework.dSYM", "Flutter.framework.dSYM", "DynPlugin.framework.dSYM", "foo.framework.dSYM"]:
            asserts.true(
                env,
                needle in inputs,
                "missing %s in XCArchive inputs: %s" % (needle, inputs),
            )
        asserts.true(
            env,
            any([b.endswith(".app.dSYM") for b in inputs]),
            "missing runner .app.dSYM in XCArchive inputs: %s" % (inputs,),
        )
    return analysistest.end(env)

_framework_dsym_off_test = analysistest.make(
    _framework_dsym_off_test_impl,
    config_settings = _dsym_config(False),
)
_framework_dsym_on_test = analysistest.make(
    _framework_dsym_on_test_impl,
    attrs = {"expect_strip": attr.bool(mandatory = True)},
    config_settings = _dsym_config(True),
)
_native_frameworks_dsym_test = analysistest.make(
    _native_frameworks_dsym_test_impl,
    attrs = {
        "expect_dsym": attr.bool(mandatory = True),
        "expected_dsyms": attr.string_list(default = ["foo.framework.dSYM"]),
    },
    config_settings = _dsym_config(True),
)
_native_frameworks_dsym_off_test = analysistest.make(
    _native_frameworks_dsym_test_impl,
    attrs = {
        "expect_dsym": attr.bool(mandatory = True),
        "expected_dsyms": attr.string_list(default = []),
    },
    config_settings = _dsym_config(False),
)
_ios_app_dsyms_test = analysistest.make(
    _ios_app_dsyms_test_impl,
    config_settings = _dsym_config(True),
)
_xcarchive_dsyms_test = analysistest.make(
    _xcarchive_dsyms_test_impl,
    config_settings = _dsym_config(True),
)
_xcarchive_adhoc_signing_test = analysistest.make(
    _xcarchive_dsyms_test_impl,
    config_settings = _dsym_config(True) | {
        str(Label("@rules_apple//apple/build_settings:signing_certificate_name")): "-",
    },
)

def _dsym_tests(name):
    """Declares iOS dSYM action-wiring, native framework, and `.xcarchive` tests."""
    write_file(
        name = name + "_dsym_dyn_plugin_m",
        out = name + "_dsym_dyn_plugin.m",
        content = [
            "#import <Foundation/Foundation.h>",
            "@interface DynPluginMarker : NSObject @end",
            "@implementation DynPluginMarker @end",
            "",
        ],
        tags = ["manual"],
    )
    objc_library(
        name = name + "_dsym_dyn_plugin_objc",
        srcs = [":" + name + "_dsym_dyn_plugin_m"],
        tags = ["manual"],
    )
    ios_framework(
        name = name + "_dsym_dyn_plugin",
        bundle_id = "com.example.dynplugin",
        bundle_name = "DynPlugin",
        families = ["iphone"],
        infoplists = ["@rules_flutter//flutter/private/runners/ios:Info.plist"],
        minimum_os_version = "15.0",
        tags = ["manual"],
        deps = [":" + name + "_dsym_dyn_plugin_objc"],
    )
    fake_application(
        name = name + "_dsym_fake_stripped_app",
        aot_object = True,
        aot_strip = True,
        debug = False,
        macho_aot = True,
        native_libs = ["libfoo.dylib"],
        tags = ["manual"],
    )
    fake_application(
        name = name + "_dsym_fake_unstripped_app",
        aot_object = True,
        aot_strip = False,
        debug = False,
        macho_aot = True,
        tags = ["manual"],
    )
    flutter_ios_framework(
        name = name + "_dsym_stripped_framework",
        application = ":" + name + "_dsym_fake_stripped_app",
        minimum_os_version = "15.0",
        tags = ["manual"],
    )
    flutter_ios_framework(
        name = name + "_dsym_unstripped_framework",
        application = ":" + name + "_dsym_fake_unstripped_app",
        minimum_os_version = "15.0",
        tags = ["manual"],
    )
    flutter_ios_native_frameworks(
        name = name + "_dsym_native_frameworks",
        application = ":" + name + "_dsym_fake_stripped_app",
        minimum_os_version = "15.0",
        tags = ["manual"],
    )
    fake_application(
        name = name + "_dsym_fake_allow_non_macho_app",
        aot_object = True,
        aot_strip = True,
        debug = False,
        macho_aot = True,
        native_libs = ["libfoo.dylib", "libbar.dylib"],
        tags = ["manual"],
    )
    flutter_ios_framework(
        name = name + "_dsym_allow_non_macho_framework",
        allow_non_macho = ["App"],
        application = ":" + name + "_dsym_fake_stripped_app",
        minimum_os_version = "15.0",
        tags = ["manual"],
    )
    flutter_ios_native_frameworks(
        name = name + "_dsym_allow_non_macho_native_frameworks",
        allow_non_macho = ["foo"],
        application = ":" + name + "_dsym_fake_allow_non_macho_app",
        minimum_os_version = "15.0",
        tags = ["manual"],
    )

    dsym_app = name + "_dsym_app"
    flutter_ios_app(
        name = dsym_app,
        application = ":" + name + "_dsym_fake_stripped_app",
        bundle_id = "com.example.dsym.ios",
        srcs = [
            "@rules_flutter//flutter/private/runners/ios:AppDelegate.swift",
            "@rules_flutter//flutter/private/runners/ios:SceneDelegate.swift",
        ],
        info_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist",
        minimum_os_version = "15.0",
        provisioning_profile = ":" + name + "_fake_profile",
        entitlements = False,
        app_icons = [],
        additional_deps = [":" + name + "_dsym_dyn_plugin"],
        tags = ["manual"],
    )
    xcarchive(
        name = name + "_dsym_xcarchive",
        bundle = ":" + dsym_app,
        tags = ["manual"],
    )

    _framework_dsym_off_test(
        name = name + "_framework_dsym_off",
        target_under_test = ":" + name + "_dsym_stripped_framework",
    )
    _framework_dsym_on_test(
        name = name + "_framework_dsym_on_stripped",
        target_under_test = ":" + name + "_dsym_stripped_framework",
        expect_strip = True,
    )
    _framework_dsym_on_test(
        name = name + "_framework_dsym_on_unstripped",
        target_under_test = ":" + name + "_dsym_unstripped_framework",
        expect_strip = False,
    )
    _native_frameworks_dsym_off_test(
        name = name + "_native_frameworks_dsym_off",
        target_under_test = ":" + name + "_dsym_native_frameworks",
        expect_dsym = False,
    )
    _native_frameworks_dsym_test(
        name = name + "_native_frameworks_dsym_on",
        target_under_test = ":" + name + "_dsym_native_frameworks",
        expect_dsym = True,
    )
    _ios_app_dsyms_test(
        name = name + "_app_dsyms",
        target_under_test = ":" + dsym_app,
    )
    _xcarchive_dsyms_test(
        name = name + "_xcarchive_dsyms",
        target_under_test = ":" + name + "_dsym_xcarchive",
    )
    _xcarchive_adhoc_signing_test(
        name = name + "_xcarchive_adhoc_signing",
        target_under_test = ":" + name + "_dsym_xcarchive",
    )
    _framework_dsym_off_test(
        name = name + "_framework_dsym_allow_non_macho_skips_dsymutil",
        target_under_test = ":" + name + "_dsym_allow_non_macho_framework",
    )
    _native_frameworks_dsym_test(
        name = name + "_native_frameworks_dsym_allow_non_macho_skips_match",
        target_under_test = ":" + name + "_dsym_allow_non_macho_native_frameworks",
        expect_dsym = True,
        expected_dsyms = ["bar.framework.dSYM"],
    )

    # Without the three tests that build an `ios_framework`: CI's `strict` job
    # leaves them out (#1890), and a suite that names them would bring them back.
    # `//flutter/tests/...` has them, so the unit tests in CI run them.
    return [
        name + "_framework_dsym_off",
        name + "_framework_dsym_on_stripped",
        name + "_framework_dsym_on_unstripped",
        name + "_native_frameworks_dsym_off",
        name + "_native_frameworks_dsym_on",
        name + "_framework_dsym_allow_non_macho_skips_dsymutil",
        name + "_native_frameworks_dsym_allow_non_macho_skips_match",
    ]

def _ios_registrant_swift_groups_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    swift_files = tut[OutputGroupInfo].swift.to_list()
    asserts.equals(env, 1, len(swift_files))
    asserts.true(
        env,
        swift_files[0].short_path.endswith("_native_plugin_registrant.swift"),
        "Expected the Swift registrant, got: %s" % [f.short_path for f in swift_files],
    )
    asserts.equals(env, 1, len(tut[DefaultInfo].files.to_list()))
    actions = analysistest.target_actions(env)
    write_actions = [a for a in actions if a.mnemonic == "FileWrite"]
    asserts.equals(env, 1, len(write_actions))
    asserts.true(env, any([f.basename.endswith("_native_plugin_registrant.swift") for f in write_actions[0].outputs.to_list()]))
    return analysistest.end(env)

_ios_registrant_swift_groups_test = analysistest.make(_ios_registrant_swift_groups_test_impl)

def _ios_registrant_objc_groups_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    groups = tut[OutputGroupInfo]
    hdrs = groups.hdrs.to_list()
    srcs = groups.srcs.to_list()
    asserts.equals(env, 1, len(hdrs))
    asserts.equals(env, 1, len(srcs))
    asserts.true(
        env,
        hdrs[0].short_path.endswith("GeneratedPluginRegistrant.h"),
        "Expected the ObjC header, got: %s" % [f.short_path for f in hdrs],
    )
    asserts.true(
        env,
        srcs[0].short_path.endswith("GeneratedPluginRegistrant.m"),
        "Expected the ObjC source, got: %s" % [f.short_path for f in srcs],
    )
    asserts.equals(env, 2, len(tut[DefaultInfo].files.to_list()))
    asserts.equals(
        env,
        None,
        getattr(groups, "swift", None),
        "The ObjC registrant must not expose a swift output group",
    )
    actions = analysistest.target_actions(env)
    write_actions = [a for a in actions if a.mnemonic == "FileWrite"]
    asserts.equals(env, 2, len(write_actions))
    out_names = [f.basename for a in write_actions for f in a.outputs.to_list()]
    asserts.true(env, "GeneratedPluginRegistrant.h" in out_names)
    asserts.true(env, "GeneratedPluginRegistrant.m" in out_names)
    return analysistest.end(env)

_ios_registrant_objc_groups_test = analysistest.make(_ios_registrant_objc_groups_test_impl)

def _registrant_tests(name):
    """Declare the registrant fixtures and the tests over them.

    Args:
      name: Prefix for every target declared here.

    Returns:
      The test target names.
    """
    fake_application(
        name = name + "_reg_app",
        debug = True,
        plugin_name = "sample_plugin",
        plugin_class = "SamplePlugin",
        tags = ["manual"],
    )
    flutter_ios_registrant_gen(
        name = name + "_reg_swift",
        application = ":" + name + "_reg_app",
        tags = ["manual"],
    )
    flutter_ios_registrant_gen(
        name = name + "_reg_objc",
        application = ":" + name + "_reg_app",
        language = "objc",
        tags = ["manual"],
    )
    flutter_ios_registrant_gen(
        name = name + "_reg_excluded",
        application = ":" + name + "_reg_app",
        exclude_plugins = ["sample_plugin"],
        tags = ["manual"],
    )
    flutter_ios_registrant_gen(
        name = name + "_reg_typo",
        application = ":" + name + "_reg_app",
        exclude_plugins = ["typo_plugin"],
        tags = ["manual"],
    )
    _ios_registrant_swift_groups_test(
        name = name + "_reg_swift_groups",
        target_under_test = ":" + name + "_reg_swift",
    )
    _ios_registrant_objc_groups_test(
        name = name + "_reg_objc_groups",
        target_under_test = ":" + name + "_reg_objc",
    )
    _ios_registrant_swift_groups_test(
        name = name + "_reg_excluded_groups",
        target_under_test = ":" + name + "_reg_excluded",
    )
    _ios_expect_failure_test(
        name = name + "_reg_typo_fails",
        target_under_test = ":" + name + "_reg_typo",
        expected_substrings = ["exclude_plugins", "typo_plugin", "sample_plugin"],
    )

    # An app excluding the only plugin: the macro forwards exclude_plugins
    # to its internal registrant, which stays a Swift registrant. The
    # objc_drift_test suite reads that registrant's bytes and proves the
    # exclusion arrived.
    excl_app = name + "_excl_app"
    flutter_ios_app(
        name = excl_app,
        application = ":" + name + "_reg_app",
        bundle_id = "com.example.excl.ios",
        srcs = [
            "@rules_flutter//flutter/private/runners/ios:AppDelegate.swift",
            "@rules_flutter//flutter/private/runners/ios:SceneDelegate.swift",
        ],
        info_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist",
        exclude_plugins = ["sample_plugin"],
        entitlements = False,
        app_icons = [],
        tags = ["manual"],
    )
    _ios_registrant_swift_groups_test(
        name = name + "_excl_app_registrant_groups",
        target_under_test = ":__%s_registrant" % excl_app,
    )

    return [
        name + "_reg_swift_groups",
        name + "_reg_objc_groups",
        name + "_reg_excluded_groups",
        name + "_reg_typo_fails",
        name + "_excl_app_registrant_groups",
    ]

def _ios_privacy_bundles_target_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)

    # Empty DefaultInfo.files prevents ios_application.resources from flattening
    # plugin manifests to the bundle root.
    asserts.equals(env, [], tut[DefaultInfo].files.to_list())
    asserts.true(env, AppleResourceInfo in tut, "expected AppleResourceInfo on %s" % tut.label)

    by_bundle = {}
    for parent, _swift_module, files_depset in tut[AppleResourceInfo].unprocessed:
        by_bundle.setdefault(parent, []).extend([f.basename for f in files_depset.to_list()])

    asserts.equals(
        env,
        [
            "CustomCameraPrivacy.bundle",
            "plugin_a_privacy.bundle",
            "plugin_a_privacy_2.bundle",
        ],
        sorted(by_bundle.keys()),
    )
    for bundle_dir, basenames in by_bundle.items():
        asserts.equals(
            env,
            ["Info.plist", "PrivacyInfo.xcprivacy"],
            sorted(basenames),
            "unexpected files inside %s" % bundle_dir,
        )

    plist_writes = [a for a in analysistest.target_actions(env) if a.mnemonic == "FileWrite"]
    asserts.equals(env, 3, len(plist_writes))
    for action in plist_writes:
        content = getattr(action, "content", "")
        if content:
            asserts.true(env, "<key>CFBundlePackageType</key>\n\t<string>BNDL</string>" in content, content)
            asserts.false(env, "CFBundleExecutable" in content, content)
    return analysistest.end(env)

_ios_privacy_bundles_target_test = analysistest.make(
    _ios_privacy_bundles_target_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:ios_multi_cpus": ["arm64"],
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter:profile")): False,
    },
)

def _ios_app_keeps_root_and_plugin_bundles_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    input_short_paths = {}
    for action in actions:
        for f in action.inputs.to_list():
            input_short_paths[f.short_path] = True

    paths = sorted(input_short_paths.keys())
    asserts.true(
        env,
        any([p.endswith("/PrivacyInfo.xcprivacy") and ".bundle/" not in p for p in paths]),
        "expected app root PrivacyInfo.xcprivacy among ios_application inputs: %s" % paths,
    )
    for bundle_dir in ("CustomCameraPrivacy.bundle", "plugin_a_privacy.bundle", "plugin_a_privacy_2.bundle"):
        asserts.true(
            env,
            any([p.endswith("/%s/PrivacyInfo.xcprivacy" % bundle_dir) for p in paths]),
            "missing %s/PrivacyInfo.xcprivacy among ios_application inputs: %s" % (bundle_dir, paths),
        )
        asserts.true(
            env,
            any([p.endswith("/%s/Info.plist" % bundle_dir) for p in paths]),
            "missing %s/Info.plist among ios_application inputs: %s" % (bundle_dir, paths),
        )
    return analysistest.end(env)

_ios_app_keeps_root_and_plugin_bundles_test = analysistest.make(
    _ios_app_keeps_root_and_plugin_bundles_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:ios_multi_cpus": ["arm64"],
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter:profile")): False,
    },
)

def _ios_privacy_manifest_bundling_tests(name):
    write_file(
        name = name + "_privacy_profile",
        out = name + "_privacy.mobileprovision",
        content = ["placeholder"],
        tags = ["manual"],
    )
    m_root = name + "_runner_privacy/PrivacyInfo.xcprivacy"
    m_own = name + "_plugin_a_own/PrivacyInfo.xcprivacy"
    m_vendored = name + "_plugin_a_vendored/PrivacyInfo.xcprivacy"
    m_named = name + "_plugin_b_named/PrivacyInfo.xcprivacy"
    for suffix, out_path in [
        ("_root_privacy", m_root),
        ("_own_privacy", m_own),
        ("_vendored_privacy", m_vendored),
        ("_named_privacy", m_named),
    ]:
        write_file(
            name = name + suffix,
            out = out_path,
            content = ["<plist/>"],
            tags = ["manual"],
        )

    fake_application(
        name = name + "_privacy_app_info",
        debug = False,
        apple_privacy_manifests = [
            ":" + name + "_own_privacy",
            ":" + name + "_vendored_privacy",
            ":" + name + "_named_privacy",
        ],
        apple_privacy_bundles = {
            m_own: "plugin_a:plugin_a_privacy",
            m_vendored: "plugin_a:plugin_a_privacy",
            m_named: "plugin_b:CustomCameraPrivacy",
        },
        tags = ["manual"],
    )
    app_name = name + "_privacy_ios_app"
    flutter_ios_app(
        name = app_name,
        application = ":" + name + "_privacy_app_info",
        bundle_id = "com.example.privacy.ios",
        srcs = [
            "@rules_flutter//flutter/private/runners/ios:AppDelegate.swift",
            "@rules_flutter//flutter/private/runners/ios:SceneDelegate.swift",
        ],
        info_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist",
        provisioning_profile = ":" + name + "_privacy_profile",
        runner_resources = [":" + name + "_root_privacy"],
        entitlements = False,
        app_icons = [],
        tags = ["manual"],
    )
    _ios_privacy_bundles_target_test(
        name = name + "_privacy_bundles_target",
        target_under_test = ":__%s_privacy_manifests" % app_name,
    )
    _ios_app_keeps_root_and_plugin_bundles_test(
        name = name + "_privacy_ios_app_inputs",
        target_under_test = ":" + app_name,
    )
    return [
        name + "_privacy_bundles_target",
        name + "_privacy_ios_app_inputs",
    ]

def ios_apple_plugin_test_suite(name):
    """Declares the iOS Apple plugin shape tests.

    Args:
        name: The test_suite name.
    """
    fixtures = apple_plugin_fixtures(name, "ios")
    native.test_suite(
        name = name,
        tests = [
            ":" + t
            for t in ios_apple_plugin_analysis_tests(name, fixtures)
        ],
    )
