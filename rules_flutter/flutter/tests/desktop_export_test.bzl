"""Analysis tests for `flutter_desktop_export` across Linux, Windows, macOS, and non-desktop rejections."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter:defs.bzl", "flutter_desktop_export")
load("//flutter:macos.bzl", "flutter_macos_app")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:flutter_linux_application.bzl", "flutter_linux_bundle_rule")
load("//flutter/private:flutter_web_application.bzl", "flutter_web_bundle")
load("//flutter/private:flutter_windows_application.bzl", "flutter_windows_bundle_rule")

visibility(["//flutter/tests/..."])

_PROFILE_FLAG = str(Label("//flutter:profile"))

def _fake_app_impl(ctx):
    assets = ctx.actions.declare_directory(ctx.label.name + "_assets")
    ctx.actions.run_shell(outputs = [assets], command = "mkdir -p " + assets.path, toolchain = None)
    icu = ctx.actions.declare_file(ctx.label.name + "_icudtl.dat")
    ctx.actions.write(icu, "")
    aot = ctx.actions.declare_file(ctx.label.name + "_libapp.so")
    ctx.actions.write(aot, "stub")
    version_file = ctx.actions.declare_file(ctx.label.name + ".version.json")
    ctx.actions.write(version_file, '{"build_name":"1.0.0","build_number":"1"}')
    return [
        FlutterApplicationInfo(
            aot_output = aot,
            aot_strip = True,
            kernel_dill = None,
            flutter_assets = assets,
            icu_data = icu,
            native_libs = [],
            apple_privacy_manifests = depset(),
            plugins = [],
            apple_plugin_libraries = depset(),
            linux_plugin_libraries = depset(),
            windows_plugin_libraries = depset(),
            mode = "release",
            flavor = ctx.attr.flavor,
            package_name = ctx.attr.package_name,
            version_file = version_file,
            build_name_override = "",
            build_number_override = "",
            target_os = ctx.attr.target_os,
            target_cpu = ctx.attr.target_cpu,
            debug_info = depset(),
        ),
    ]

_fake_app = rule(
    doc = "Fake Flutter application returning FlutterApplicationInfo for desktop_export tests.",
    implementation = _fake_app_impl,
    attrs = {
        "flavor": attr.string(default = ""),
        "package_name": attr.string(default = "sample_app"),
        "target_cpu": attr.string(default = "x64"),
        "target_os": attr.string(default = "linux"),
    },
)

def _fake_runner_impl(ctx):
    exe = ctx.actions.declare_file(ctx.label.name + (".exe" if ctx.attr.windows else ""))
    ctx.actions.write(exe, "")
    return [DefaultInfo(files = depset([exe]))]

_fake_runner = rule(
    doc = "Fake desktop runner binary for desktop_export tests.",
    implementation = _fake_runner_impl,
    attrs = {"windows": attr.bool(default = False)},
)

def _export_check_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    asserts.true(env, DefaultInfo in target, "Expected DefaultInfo on %s" % target.label)
    exe = target[DefaultInfo].files_to_run.executable
    asserts.true(env, exe != None, "Expected executable launcher on %s" % target.label)

    write_actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "FileWrite"]
    asserts.equals(env, 1, len(write_actions), "Expected one FileWrite action for config JSON")
    cfg = json.decode(write_actions[0].content)
    asserts.equals(env, ctx.attr.expected_platform, cfg["platform"])
    asserts.equals(env, ctx.attr.expected_mode, cfg["mode"])
    asserts.equals(env, ctx.attr.expected_cpu, cfg["cpu"])
    asserts.equals(env, ctx.attr.expected_flavor, cfg["flavor"])
    asserts.equals(env, ctx.attr.expected_app_name, cfg["app_name"])
    asserts.equals(env, ctx.attr.expected_dest, cfg["dest"])
    asserts.true(env, bool(cfg["bundle_rlocation"]), "bundle_rlocation must be non-empty")

    runfile_paths = [f.short_path for f in target[DefaultInfo].default_runfiles.files.to_list()]
    asserts.true(
        env,
        any([p.endswith(".export_config.json") for p in runfile_paths]),
        "Config JSON missing from runfiles: %s" % runfile_paths,
    )
    asserts.true(
        env,
        any([p.endswith(ctx.attr.expected_bundle_suffix) for p in runfile_paths]),
        "Expected bundle ending with %r in runfiles: %s" % (ctx.attr.expected_bundle_suffix, runfile_paths),
    )
    return analysistest.end(env)

_EXPORT_ATTRS = {
    "expected_app_name": attr.string(mandatory = True),
    "expected_bundle_suffix": attr.string(mandatory = True),
    "expected_cpu": attr.string(mandatory = True),
    "expected_dest": attr.string(default = ""),
    "expected_flavor": attr.string(default = ""),
    "expected_mode": attr.string(mandatory = True),
    "expected_platform": attr.string(mandatory = True),
}

_linux_export_test = analysistest.make(
    _export_check_impl,
    attrs = _EXPORT_ATTRS,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        _PROFILE_FLAG: False,
    },
)

_windows_export_test = analysistest.make(
    _export_check_impl,
    attrs = _EXPORT_ATTRS,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:platforms": str(Label("//flutter/platforms:windows_x64")),
        _PROFILE_FLAG: False,
    },
)

_macos_export_test = analysistest.make(
    _export_check_impl,
    attrs = _EXPORT_ATTRS,
    config_settings = {
        "//command_line_option:apple_generate_dsym": False,
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:macos_cpus": ["arm64"],
        "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        _PROFILE_FLAG: False,
    },
)

def _reject_non_desktop_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "expected a linux, windows, or macos app target")
    return analysistest.end(env)

_reject_non_desktop_test = analysistest.make(_reject_non_desktop_impl, expect_failure = True)

def desktop_export_test_suite(name):
    """Declares analysis tests for `flutter_desktop_export`.

    Args:
      name: Name of the aggregated `test_suite`.
    """
    tests = []

    _fake_app(
        name = name + "_linux_src",
        flavor = "pro",
        package_name = "export_linux_pkg",
        target_cpu = "x64",
        target_os = "linux",
        tags = ["manual"],
    )
    _fake_runner(name = name + "_linux_runner", tags = ["manual"])
    flutter_linux_bundle_rule(
        name = name + "_linux_bundle",
        app_name = "ExportLinux",
        application = ":" + name + "_linux_src",
        runner = ":" + name + "_linux_runner",
        tags = ["manual"],
    )
    flutter_desktop_export(
        name = name + "_export_linux",
        app = ":" + name + "_linux_bundle",
        dest = "custom_out",
        tags = ["manual"],
    )
    _linux_export_test(
        name = name + "_linux_check",
        expected_app_name = "ExportLinux",
        expected_bundle_suffix = "/ExportLinux",
        expected_cpu = "x64",
        expected_dest = "custom_out",
        expected_flavor = "pro",
        expected_mode = "release",
        expected_platform = "linux",
        target_under_test = ":" + name + "_export_linux",
    )
    tests.append(name + "_linux_check")

    _fake_app(
        name = name + "_win_src",
        package_name = "export_win_pkg",
        target_cpu = "x64",
        target_os = "windows",
        tags = ["manual"],
    )
    _fake_runner(name = name + "_win_runner", tags = ["manual"], windows = True)
    flutter_windows_bundle_rule(
        name = name + "_win_bundle",
        app_name = "ExportWin",
        application = ":" + name + "_win_src",
        runner = ":" + name + "_win_runner",
        tags = ["manual"],
    )
    flutter_desktop_export(
        name = name + "_export_win",
        app = ":" + name + "_win_bundle",
        tags = ["manual"],
    )
    _windows_export_test(
        name = name + "_win_check",
        expected_app_name = "ExportWin",
        expected_bundle_suffix = "/ExportWin",
        expected_cpu = "x64",
        expected_mode = "release",
        expected_platform = "windows",
        target_under_test = ":" + name + "_export_win",
    )
    tests.append(name + "_win_check")

    _fake_app(
        name = name + "_macos_src",
        package_name = "export_macos_pkg",
        target_cpu = "arm64",
        target_os = "macos",
        tags = ["manual"],
    )
    write_file(
        name = name + "_macos_entitlements",
        out = name + "_macos.entitlements",
        content = [
            '<?xml version="1.0" encoding="UTF-8"?>',
            '<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>',
        ],
        tags = ["manual"],
    )
    flutter_macos_app(
        name = name + "_macos_app",
        app_icons = [],
        app_name = "ExportMacApp",
        application = ":" + name + "_macos_src",
        bundle_id = "com.example.export.macos",
        entitlements = ":" + name + "_macos_entitlements",
        info_plist = "@rules_flutter//flutter/private/runners/macos:Info.plist",
        menu_xib = "@rules_flutter//flutter/private/runners/macos:MainMenu.xib",
        srcs = [
            "@rules_flutter//flutter/private/runners/macos:AppDelegate.swift",
            "@rules_flutter//flutter/private/runners/macos:MainFlutterWindow.swift",
        ],
        tags = ["manual"],
    )
    flutter_desktop_export(
        name = name + "_export_macos",
        app = ":" + name + "_macos_app",
        tags = ["manual"],
    )
    _macos_export_test(
        name = name + "_macos_check",
        expected_app_name = "ExportMacApp",
        expected_bundle_suffix = ".zip",
        expected_cpu = "arm64",
        expected_mode = "release",
        expected_platform = "macos",
        target_under_test = ":" + name + "_export_macos",
    )
    tests.append(name + "_macos_check")

    write_file(
        name = name + "_web_pubspec",
        out = name + "_web_pubspec.yaml",
        content = [
            "name: web_export_pkg",
            "environment:",
            "  sdk: ^3.12.0",
        ],
        tags = ["manual"],
    )
    flutter_web_bundle(
        name = name + "_web_bundle",
        main = "web_fixture_main.dart",
        package_name = "web_export_pkg",
        pubspec = ":" + name + "_web_pubspec",
        tags = ["manual"],
    )
    flutter_desktop_export(
        name = name + "_export_web",
        app = ":" + name + "_web_bundle",
        tags = ["manual"],
    )
    _reject_non_desktop_test(
        name = name + "_rejects_web",
        target_under_test = ":" + name + "_export_web",
    )
    tests.append(name + "_rejects_web")

    native.test_suite(
        name = name,
        tests = [":" + t for t in tests],
    )
