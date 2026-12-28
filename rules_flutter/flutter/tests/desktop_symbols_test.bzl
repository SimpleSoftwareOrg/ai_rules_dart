"""Analysis, unit, and build tests for desktop `<name>_symbols` and output-group forwarding (#535)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:build_test.bzl", "build_test")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_dart//dart:defs.bzl", "dart_test")
load("//flutter:defs.bzl", "flutter_application")
load("//flutter:linux.bzl", "flutter_linux_app", "flutter_linux_bundle")
load("//flutter:providers.bzl", "FlutterApplicationInfo", "FlutterBundleInfo")
load("//flutter:windows.bzl", "flutter_windows_app", "flutter_windows_bundle")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:desktop_symbols.bzl", "declare_desktop_app_symbols")
load(":release_target.bzl", "release_target")

visibility(["//flutter/tests/..."])

_LINUX_X64_OPT_SETTINGS = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:linux_x64"))],
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
    str(Label("//flutter:desktop_beta_notice")): False,
    str(Label("//flutter:profile")): False,
}

_LINUX_ARM64_OPT_SETTINGS = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:linux_arm64"))],
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_arm64")),
    str(Label("//flutter:desktop_beta_notice")): False,
    str(Label("//flutter:profile")): False,
}

_LINUX_X64_PROFILE_SETTINGS = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:linux_x64"))],
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
    str(Label("//flutter:desktop_beta_notice")): False,
    str(Label("//flutter:profile")): True,
}

_LINUX_X64_DBG_SETTINGS = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:linux_x64"))],
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
    str(Label("//flutter:desktop_beta_notice")): False,
    str(Label("//flutter:profile")): False,
}

_WINDOWS_X64_OPT_SETTINGS = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:windows_x64"))],
    "//command_line_option:platforms": str(Label("//flutter/platforms:windows_x64")),
    str(Label("//flutter:desktop_beta_notice")): False,
    str(Label("//flutter:profile")): False,
}

_WINDOWS_X64_DBG_SETTINGS = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:windows_x64"))],
    "//command_line_option:platforms": str(Label("//flutter/platforms:windows_x64")),
    str(Label("//flutter:desktop_beta_notice")): False,
    str(Label("//flutter:profile")): False,
}

def _fake_desktop_app_impl(ctx):
    is_win = ctx.target_platform_has_constraint(
        ctx.attr._windows_os[platform_common.ConstraintValueInfo],
    )
    is_arm64 = ctx.target_platform_has_constraint(
        ctx.attr._arm64_cpu[platform_common.ConstraintValueInfo],
    )
    os_name = "windows" if is_win else "linux"
    arch = "arm64" if is_arm64 else "x64"
    suffix = "%s-%s" % (os_name, arch)

    is_dbg = ctx.var.get("COMPILATION_MODE", "fastbuild") == "dbg"
    mode = "debug" if is_dbg else ("profile" if ctx.attr.profile else "release")

    assets = ctx.actions.declare_directory(ctx.label.name + "_assets")
    ctx.actions.run_shell(outputs = [assets], command = "mkdir -p \"$1\"", arguments = [assets.path], toolchain = None)
    icu = ctx.actions.declare_file(ctx.label.name + "_icudtl.dat")
    ctx.actions.write(icu, "ICU")

    kernel = None
    aot = None
    debug_file = None
    map_file = None
    output_groups = {}
    if mode == "debug":
        kernel = ctx.actions.declare_file(ctx.label.name + ".dill")
        ctx.actions.write(kernel, "DILL")
    else:
        aot = ctx.actions.declare_file(ctx.label.name + ".so")
        ctx.actions.write(aot, "AOT")
        if ctx.attr.split_debug_info:
            debug_file = ctx.actions.declare_file("%s.%s.symbols" % (ctx.label.name, suffix))
            ctx.actions.write(debug_file, "SYM:" + suffix)
            output_groups["debug_info"] = depset([debug_file])
        if ctx.attr.obfuscate:
            map_file = ctx.actions.declare_file("%s.%s.obfuscation_map.json" % (ctx.label.name, suffix))
            ctx.actions.write(map_file, "[\"MyApp\"]")
            output_groups["obfuscation_map"] = depset([map_file])

    return [
        DefaultInfo(files = depset([icu])),
        FlutterApplicationInfo(
            aot_output = aot,
            aot_strip = ctx.attr.obfuscate and mode != "debug",
            obfuscation_map = map_file,
            debug_info = depset([debug_file] if debug_file else []),
            kernel_dill = kernel,
            flutter_assets = assets,
            icu_data = icu,
            native_libs = [],
            apple_privacy_manifests = depset(),
            plugins = [],
            apple_plugin_libraries = depset(),
            linux_plugin_libraries = depset(),
            windows_plugin_libraries = depset(),
            is_debug = mode == "debug",
            mode = mode,
            package_name = "desktop_symbols_fixture",
            target_os = os_name,
            target_cpu = arch,
        ),
        OutputGroupInfo(**output_groups),
    ]

_fake_desktop_app = rule(
    implementation = _fake_desktop_app_impl,
    attrs = {
        "obfuscate": attr.bool(default = False),
        "profile": attr.bool(default = False),
        "split_debug_info": attr.bool(default = False),
        "_arm64_cpu": attr.label(default = Label("@platforms//cpu:aarch64")),
        "_windows_os": attr.label(default = Label("@platforms//os:windows")),
    },
)

def _bundle_forwarding_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)

    # Bundle DefaultInfo must stay unchanged: only the single app bundle directory.
    default_files = tut[DefaultInfo].files.to_list()
    asserts.equals(env, 1, len(default_files), "expected single bundle directory output, got %s" % default_files)
    asserts.true(env, default_files[0].is_directory, "expected directory output, got %s" % default_files[0])

    asserts.true(env, OutputGroupInfo in tut, "bundle must return OutputGroupInfo")
    asserts.true(env, FlutterBundleInfo in tut)
    og = tut[OutputGroupInfo]
    debug_basenames = sorted([f.basename for f in og.debug_info.to_list()])
    map_basenames = sorted([f.basename for f in og.obfuscation_map.to_list()])
    asserts.equals(env, ctx.attr.expected_debug_info, debug_basenames)
    asserts.equals(env, ctx.attr.expected_obfuscation_map, map_basenames)
    asserts.equals(env, ctx.attr.expected_debug_info, sorted([f.basename for f in tut[FlutterBundleInfo].symbols.to_list()]))
    return analysistest.end(env)

def _make_bundle_forwarding_test(config_settings):
    return analysistest.make(
        _bundle_forwarding_test_impl,
        config_settings = config_settings,
        attrs = {
            "expected_debug_info": attr.string_list(),
            "expected_obfuscation_map": attr.string_list(),
        },
    )

_linux_x64_bundle_forwarding_test = _make_bundle_forwarding_test(_LINUX_X64_OPT_SETTINGS)
_linux_arm64_bundle_forwarding_test = _make_bundle_forwarding_test(_LINUX_ARM64_OPT_SETTINGS)
_windows_x64_bundle_forwarding_test = _make_bundle_forwarding_test(_WINDOWS_X64_OPT_SETTINGS)

def _symbols_present_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)

    default_basenames = sorted([f.basename for f in tut[DefaultInfo].files.to_list()])
    expected_all = sorted(ctx.attr.expected_debug_info + ctx.attr.expected_obfuscation_map)
    asserts.equals(env, expected_all, default_basenames)

    og = tut[OutputGroupInfo]
    asserts.equals(env, sorted(ctx.attr.expected_debug_info), sorted([f.basename for f in og.debug_info.to_list()]))
    asserts.equals(env, sorted(ctx.attr.expected_obfuscation_map), sorted([f.basename for f in og.obfuscation_map.to_list()]))
    return analysistest.end(env)

def _make_symbols_present_test(config_settings):
    return analysistest.make(
        _symbols_present_test_impl,
        config_settings = config_settings,
        attrs = {
            "expected_debug_info": attr.string_list(),
            "expected_obfuscation_map": attr.string_list(),
        },
    )

_linux_x64_symbols_present_test = _make_symbols_present_test(_LINUX_X64_OPT_SETTINGS)
_linux_arm64_symbols_present_test = _make_symbols_present_test(_LINUX_ARM64_OPT_SETTINGS)
_linux_x64_profile_symbols_present_test = _make_symbols_present_test(_LINUX_X64_PROFILE_SETTINGS)
_windows_x64_symbols_present_test = _make_symbols_present_test(_WINDOWS_X64_OPT_SETTINGS)

def _symbols_missing_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    missing = [a for a in actions if a.mnemonic == "FlutterDesktopSymbolsMissing"]
    asserts.equals(env, 1, len(missing), "expected FlutterDesktopSymbolsMissing action, got %s" % [a.mnemonic for a in actions])
    if missing:
        msg = " ".join(missing[0].argv)
        for needle in ctx.attr.expected_substrings:
            asserts.true(env, needle in msg, "expected %r in diagnostic %r" % (needle, msg))
    return analysistest.end(env)

def _make_symbols_missing_test(config_settings):
    return analysistest.make(
        _symbols_missing_test_impl,
        config_settings = config_settings,
        attrs = {"expected_substrings": attr.string_list()},
    )

_linux_x64_symbols_missing_test = _make_symbols_missing_test(_LINUX_X64_OPT_SETTINGS)
_linux_dbg_symbols_missing_test = _make_symbols_missing_test(_LINUX_X64_DBG_SETTINGS)
_windows_x64_symbols_missing_test = _make_symbols_missing_test(_WINDOWS_X64_OPT_SETTINGS)
_windows_dbg_symbols_missing_test = _make_symbols_missing_test(_WINDOWS_X64_DBG_SETTINGS)

def _manual_tag_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.true(env, "manual" in ctx.attr.actual_tags, "expected manual in %s" % ctx.attr.actual_tags)
    asserts.true(env, "custom_tag" in ctx.attr.actual_tags, "expected custom_tag in %s" % ctx.attr.actual_tags)
    return analysistest.end(env)

_manual_tag_test = analysistest.make(
    _manual_tag_test_impl,
    config_settings = _LINUX_X64_OPT_SETTINGS,
    attrs = {"actual_tags": attr.string_list()},
)

_windows_manual_tag_test = analysistest.make(
    _manual_tag_test_impl,
    config_settings = _WINDOWS_X64_OPT_SETTINGS,
    attrs = {"actual_tags": attr.string_list()},
)

def desktop_symbols_test_suite(name):
    """Declares analysis, unit, and build tests for desktop `_symbols` and output groups.

    Args:
      name: The test_suite target name.
    """
    write_file(
        name = name + "_main_src",
        out = name + "_main.dart",
        content = ["void main() {}"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_runner_src",
        out = name + "_runner_bin",
        content = ["#!/bin/sh"],
        is_executable = True,
        tags = ["manual"],
    )
    write_file(
        name = name + "_windows_runner_src",
        out = name + "_runner.exe",
        content = ["MZ"],
        tags = ["manual"],
    )

    # -- Fake-app bundle tests (fast, cross-OS, cover Linux x64/arm64 + Windows x64) --
    _fake_desktop_app(
        name = name + "_fake_rel",
        obfuscate = True,
        split_debug_info = True,
        tags = ["manual"],
    )
    _fake_desktop_app(
        name = name + "_fake_profile",
        obfuscate = False,
        profile = True,
        split_debug_info = True,
        tags = ["manual"],
    )
    _fake_desktop_app(
        name = name + "_fake_off",
        obfuscate = False,
        split_debug_info = False,
        tags = ["manual"],
    )

    flutter_linux_bundle(
        name = name + "_linux_bundle_rel",
        application = ":" + name + "_fake_rel",
        runner = ":" + name + "_runner_src",
        tags = ["manual"],
    )
    declare_desktop_app_symbols(
        name = name + "_linux_bundle_rel",
        application = ":" + name + "_fake_rel",
        tags = ["custom_tag"],
        visibility = None,
    )

    flutter_linux_bundle(
        name = name + "_linux_bundle_profile",
        application = ":" + name + "_fake_profile",
        runner = ":" + name + "_runner_src",
        tags = ["manual"],
    )
    declare_desktop_app_symbols(
        name = name + "_linux_bundle_profile",
        application = ":" + name + "_fake_profile",
        tags = [],
        visibility = None,
    )

    flutter_linux_bundle(
        name = name + "_linux_bundle_off",
        application = ":" + name + "_fake_off",
        runner = ":" + name + "_runner_src",
        tags = ["manual"],
    )
    declare_desktop_app_symbols(
        name = name + "_linux_bundle_off",
        application = ":" + name + "_fake_off",
        tags = [],
        visibility = None,
    )

    flutter_windows_bundle(
        name = name + "_windows_bundle_rel",
        application = ":" + name + "_fake_rel",
        runner = ":" + name + "_windows_runner_src",
        tags = ["manual"],
    )
    declare_desktop_app_symbols(
        name = name + "_windows_bundle_rel",
        application = ":" + name + "_fake_rel",
        tags = ["custom_tag"],
        visibility = None,
        target_compatible_with = ["@platforms//os:windows"],
    )

    flutter_windows_bundle(
        name = name + "_windows_bundle_off",
        application = ":" + name + "_fake_off",
        runner = ":" + name + "_windows_runner_src",
        tags = ["manual"],
    )
    declare_desktop_app_symbols(
        name = name + "_windows_bundle_off",
        application = ":" + name + "_fake_off",
        tags = [],
        visibility = None,
        target_compatible_with = ["@platforms//os:windows"],
    )

    # -- Macro end-to-end analysis with real flutter_application & flutter_linux_app / flutter_windows_app --
    flutter_application(
        name = name + "_real_app_rel",
        package_name = "desktop_symbols_real",
        main = ":" + name + "_main_src",
        obfuscate = True,
        split_debug_info = True,
        tags = ["manual"],
        deps = ["//flutter/tests/icon_tree_shake_fixture:flutter_stub"],
    )
    flutter_application(
        name = name + "_real_app_off",
        package_name = "desktop_symbols_real",
        main = ":" + name + "_main_src",
        obfuscate = False,
        split_debug_info = False,
        tags = ["manual"],
        deps = ["//flutter/tests/icon_tree_shake_fixture:flutter_stub"],
    )
    flutter_linux_app(
        name = name + "_linux_macro_rel",
        application = ":" + name + "_real_app_rel",
        tags = ["manual"],
    )
    flutter_linux_app(
        name = name + "_linux_macro_off",
        application = ":" + name + "_real_app_off",
        tags = ["manual"],
    )
    flutter_windows_app(
        name = name + "_windows_macro_rel",
        application = ":" + name + "_real_app_rel",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:windows"],
    )

    tests = []

    _linux_x64_bundle_forwarding_test(
        name = name + "_linux_bundle_forwards_x64",
        size = "small",
        target_under_test = ":" + name + "_linux_bundle_rel",
        expected_debug_info = [name + "_fake_rel.linux-x64.symbols"],
        expected_obfuscation_map = [name + "_fake_rel.linux-x64.obfuscation_map.json"],
    )
    tests.append(name + "_linux_bundle_forwards_x64")

    _linux_arm64_bundle_forwarding_test(
        name = name + "_linux_bundle_forwards_arm64",
        size = "small",
        target_under_test = ":" + name + "_linux_bundle_rel",
        expected_debug_info = [name + "_fake_rel.linux-arm64.symbols"],
        expected_obfuscation_map = [name + "_fake_rel.linux-arm64.obfuscation_map.json"],
    )
    tests.append(name + "_linux_bundle_forwards_arm64")

    _windows_x64_bundle_forwarding_test(
        name = name + "_windows_bundle_forwards_x64",
        size = "small",
        target_under_test = ":" + name + "_windows_bundle_rel",
        expected_debug_info = [name + "_fake_rel.windows-x64.symbols"],
        expected_obfuscation_map = [name + "_fake_rel.windows-x64.obfuscation_map.json"],
    )
    tests.append(name + "_windows_bundle_forwards_x64")

    _linux_x64_symbols_present_test(
        name = name + "_linux_bundle_symbols_x64",
        size = "small",
        target_under_test = ":" + name + "_linux_bundle_rel_symbols",
        expected_debug_info = [name + "_fake_rel.linux-x64.symbols"],
        expected_obfuscation_map = [name + "_fake_rel.linux-x64.obfuscation_map.json"],
    )
    tests.append(name + "_linux_bundle_symbols_x64")

    _linux_x64_symbols_present_test(
        name = name + "_linux_macro_symbols_x64",
        size = "small",
        target_compatible_with = ["@platforms//os:linux"],
        target_under_test = ":" + name + "_linux_macro_rel_symbols",
        expected_debug_info = [name + "_real_app_rel.linux-x64.symbols"],
        expected_obfuscation_map = [name + "_real_app_rel.linux-x64.obfuscation_map.json"],
    )
    tests.append(name + "_linux_macro_symbols_x64")

    _linux_arm64_symbols_present_test(
        name = name + "_linux_bundle_symbols_arm64",
        size = "small",
        target_under_test = ":" + name + "_linux_bundle_rel_symbols",
        expected_debug_info = [name + "_fake_rel.linux-arm64.symbols"],
        expected_obfuscation_map = [name + "_fake_rel.linux-arm64.obfuscation_map.json"],
    )
    tests.append(name + "_linux_bundle_symbols_arm64")

    _linux_x64_profile_symbols_present_test(
        name = name + "_linux_bundle_symbols_profile",
        size = "small",
        target_under_test = ":" + name + "_linux_bundle_profile_symbols",
        expected_debug_info = [name + "_fake_profile.linux-x64.symbols"],
        expected_obfuscation_map = [],
    )
    tests.append(name + "_linux_bundle_symbols_profile")

    _windows_x64_symbols_present_test(
        name = name + "_windows_bundle_symbols_x64",
        size = "small",
        target_under_test = ":" + name + "_windows_bundle_rel_symbols",
        expected_debug_info = [name + "_fake_rel.windows-x64.symbols"],
        expected_obfuscation_map = [name + "_fake_rel.windows-x64.obfuscation_map.json"],
    )
    tests.append(name + "_windows_bundle_symbols_x64")

    _windows_x64_symbols_present_test(
        name = name + "_windows_macro_symbols_x64",
        size = "small",
        target_compatible_with = ["@platforms//os:windows"],
        target_under_test = ":" + name + "_windows_macro_rel_symbols",
        expected_debug_info = [name + "_real_app_rel.windows-x64.symbols"],
        expected_obfuscation_map = [name + "_real_app_rel.windows-x64.obfuscation_map.json"],
    )
    tests.append(name + "_windows_macro_symbols_x64")

    _linux_x64_symbols_missing_test(
        name = name + "_linux_macro_symbols_missing",
        size = "small",
        target_compatible_with = ["@platforms//os:linux"],
        target_under_test = ":" + name + "_linux_macro_off_symbols",
        expected_substrings = ["split_debug_info = True", ":" + name + "_real_app_off"],
    )
    tests.append(name + "_linux_macro_symbols_missing")

    _linux_dbg_symbols_missing_test(
        name = name + "_linux_macro_symbols_debug",
        size = "small",
        target_compatible_with = ["@platforms//os:linux"],
        target_under_test = ":" + name + "_linux_macro_rel_symbols",
        expected_substrings = ["-c dbg", "split_debug_info = True", ":" + name + "_real_app_rel"],
    )
    tests.append(name + "_linux_macro_symbols_debug")

    _windows_x64_symbols_missing_test(
        name = name + "_windows_bundle_symbols_missing",
        size = "small",
        target_under_test = ":" + name + "_windows_bundle_off_symbols",
        expected_substrings = ["split_debug_info = True", ":" + name + "_fake_off"],
    )
    tests.append(name + "_windows_bundle_symbols_missing")

    _windows_dbg_symbols_missing_test(
        name = name + "_windows_bundle_symbols_debug",
        size = "small",
        target_under_test = ":" + name + "_windows_bundle_rel_symbols",
        expected_substrings = ["-c dbg", "split_debug_info = True", ":" + name + "_fake_rel"],
    )
    tests.append(name + "_windows_bundle_symbols_debug")

    _manual_tag_test(
        name = name + "_declare_keeps_manual_tag",
        size = "small",
        target_under_test = ":" + name + "_linux_bundle_rel_symbols",
        actual_tags = native.existing_rule(name + "_linux_bundle_rel_symbols")["tags"],
    )
    tests.append(name + "_declare_keeps_manual_tag")

    _windows_manual_tag_test(
        name = name + "_windows_declare_keeps_manual_tag",
        size = "small",
        target_under_test = ":" + name + "_windows_bundle_rel_symbols",
        actual_tags = native.existing_rule(name + "_windows_bundle_rel_symbols")["tags"],
    )
    tests.append(name + "_windows_declare_keeps_manual_tag")

    release_symbols = name + "_linux_release_symbols"
    release_target(
        name = release_symbols,
        tags = ["manual"],
        target = ":" + name + "_linux_bundle_rel_symbols",
    )
    build_test(
        name = name + "_linux_symbols_build_test",
        size = "small",
        targets = [release_symbols],
        target_compatible_with = HOST_COMPATIBLE,
    )
    tests.append(name + "_linux_symbols_build_test")

    dart_test(
        name = name + "_action_execution_test",
        size = "small",
        data = [
            release_symbols,
            "//flutter/private/tools:apple_symbols",
        ],
        env = {
            "LINUX_RELEASE_SYMBOLS": "$(rlocationpaths " + release_symbols + ")",
            "SYMBOLS_TOOL": "$(rlocationpath //flutter/private/tools:apple_symbols)",
        },
        main = "desktop_symbols_action_test.dart",
        target_compatible_with = HOST_COMPATIBLE,
        deps = [
            "@rules_dart//dart/runfiles",
            "@tool_deps//:test",
        ],
    )
    tests.append(name + "_action_execution_test")

    native.test_suite(
        name = name,
        tests = tests,
    )
