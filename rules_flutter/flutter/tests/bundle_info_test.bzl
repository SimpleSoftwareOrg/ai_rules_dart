"""Unit and analysis tests for `FlutterBundleInfo` and `flutter_bundle_info`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_apple//apple:providers.bzl", "AppleBundleInfo")
load("//flutter:android.bzl", "flutter_android_aar")
load("//flutter:defs.bzl", "flutter_bundle_info")
load("//flutter:ios.bzl", "flutter_ios_app")
load("//flutter:macos.bzl", "flutter_macos_app")
load("//flutter:providers.bzl", "FlutterApplicationInfo", "FlutterBundleInfo")
load("//flutter/private:flutter_android_application.bzl", flutter_android_bundle = "flutter_android_bundle_internal")
load("//flutter/private:flutter_bundle_info.bzl", "make_flutter_bundle_info")
load("//flutter/private:flutter_linux_application.bzl", "flutter_linux_bundle_rule")
load("//flutter/private:flutter_web_application.bzl", "flutter_web_bundle")
load("//flutter/private:flutter_windows_application.bzl", "flutter_windows_bundle_rule")
load("//flutter/private/android_model:rules.bzl", "rdf_apk", "rdf_bundle")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_BUILD_NAME_FLAG = str(Label("//flutter:build_name"))
_BUILD_NUMBER_FLAG = str(Label("//flutter:build_number"))
_PROFILE_FLAG = str(Label("//flutter:profile"))

def _fake_bundle_app_impl(ctx):
    assets = ctx.actions.declare_directory(ctx.label.name + "_assets")
    ctx.actions.run_shell(outputs = [assets], command = "mkdir -p " + assets.path, toolchain = None)
    icu = ctx.actions.declare_file(ctx.label.name + "_icudtl.dat")
    ctx.actions.write(icu, "")

    is_dbg = ctx.var.get("COMPILATION_MODE", "fastbuild") == "dbg"
    is_profile = ctx.attr.profile
    if is_dbg:
        mode = "debug"
    elif is_profile:
        mode = "profile"
    else:
        mode = "release"

    kernel = None
    aot = None
    symbols = []
    if mode == "debug":
        kernel = ctx.actions.declare_file(ctx.label.name + ".dill")
        ctx.actions.write(kernel, "")
    else:
        aot = ctx.actions.declare_file(ctx.label.name + "_libapp.so")
        ctx.actions.write(aot, "stub")
        if ctx.attr.with_symbols:
            sym = ctx.actions.declare_file(ctx.label.name + ".symbols")
            ctx.actions.write(sym, "sym")
            symbols.append(sym)

    version_file = None
    if ctx.attr.with_version_file:
        version_file = ctx.actions.declare_file(ctx.label.name + ".version.json")
        ctx.actions.write(version_file, '{"build_name":"1.2.3","build_number":"4"}')

    build_name_override = ctx.attr.build_name_override
    build_number_override = ctx.attr.build_number_override

    return [
        FlutterApplicationInfo(
            aot_output = aot,
            aot_strip = mode != "debug",
            kernel_dill = kernel,
            flutter_assets = assets,
            icu_data = icu,
            native_libs = [],
            apple_privacy_manifests = depset(),
            plugins = [],
            apple_plugin_libraries = depset(),
            linux_plugin_libraries = depset(),
            windows_plugin_libraries = depset(),
            mode = mode,
            package_name = ctx.attr.package_name,
            version_file = version_file,
            build_name_override = build_name_override,
            build_number_override = build_number_override,
            target_os = ctx.attr.target_os,
            target_cpu = ctx.attr.target_cpu,
            debug_info = depset(symbols),
        ),
    ]

_fake_bundle_app = rule(
    implementation = _fake_bundle_app_impl,
    attrs = {
        "build_name_override": attr.string(),
        "build_number_override": attr.string(),
        "package_name": attr.string(default = "sample_app"),
        "profile": attr.bool(default = False),
        "target_cpu": attr.string(default = "x64"),
        "target_os": attr.string(default = "linux"),
        "with_symbols": attr.bool(default = False),
        "with_version_file": attr.bool(default = True),
    },
)

def _fake_runner_impl(ctx):
    exe = ctx.actions.declare_file(ctx.label.name + (".exe" if ctx.attr.windows else ""))
    ctx.actions.write(exe, "")
    return [DefaultInfo(files = depset([exe]))]

_fake_runner = rule(
    implementation = _fake_runner_impl,
    attrs = {"windows": attr.bool(default = False)},
)

def _fake_file_impl(ctx):
    f = ctx.actions.declare_file(ctx.attr.filename)
    ctx.actions.write(f, ctx.attr.content)
    return [DefaultInfo(files = depset([f]))]

_fake_file = rule(
    implementation = _fake_file_impl,
    attrs = {
        "content": attr.string(default = "data"),
        "filename": attr.string(mandatory = True),
    },
)

# -- Unit tests for make_flutter_bundle_info -----------------------------------

def _make_helper_defaults_test_impl(ctx):
    env = unittest.begin(ctx)
    bundle_file = ctx.actions.declare_file(ctx.label.name + "_bundle")
    ctx.actions.write(bundle_file, "")
    version_file = ctx.actions.declare_file(ctx.label.name + ".version.json")
    ctx.actions.write(version_file, "{}")
    sym_file = ctx.actions.declare_file(ctx.label.name + ".symbols")
    ctx.actions.write(sym_file, "")

    app_info = FlutterApplicationInfo(
        aot_strip = False,
        mode = "profile",
        package_name = "my_pkg",
        version_file = version_file,
        build_name_override = "2.1.0",
        build_number_override = "",
        debug_info = depset([sym_file]),
    )
    info = make_flutter_bundle_info(
        platform = "linux",
        bundle = bundle_file,
        executable_path = "my_app",
        app_name = "",
        application_id = "",
        application = app_info,
    )
    asserts.equals(env, "linux", info.platform)
    asserts.equals(env, "profile", info.mode)
    asserts.equals(env, bundle_file, info.bundle)
    asserts.equals(env, "my_app", info.executable_path)
    asserts.equals(env, None, info.app_name)
    asserts.equals(env, None, info.application_id)
    asserts.equals(env, "2.1.0", info.build_name)
    asserts.equals(env, version_file, info.build_number)
    asserts.equals(env, [sym_file], info.symbols.to_list())
    asserts.equals(env, app_info, info.application)
    return unittest.end(env)

def _make_helper_no_app_test_impl(ctx):
    env = unittest.begin(ctx)
    bundle_dir = ctx.actions.declare_file(ctx.label.name + "_web")
    ctx.actions.write(bundle_dir, "")
    info = make_flutter_bundle_info(
        platform = "web",
        mode = "release",
        bundle = bundle_dir,
        app_name = "web_app",
    )
    asserts.equals(env, "web", info.platform)
    asserts.equals(env, "release", info.mode)
    asserts.equals(env, bundle_dir, info.bundle)
    asserts.equals(env, None, info.executable_path)
    asserts.equals(env, "web_app", info.app_name)
    asserts.equals(env, None, info.application_id)
    asserts.equals(env, None, info.build_name)
    asserts.equals(env, None, info.build_number)
    asserts.equals(env, [], info.symbols.to_list())
    asserts.equals(env, None, info.application)
    return unittest.end(env)

_make_helper_defaults_test = unittest.make(_make_helper_defaults_test_impl)
_make_helper_no_app_test = unittest.make(_make_helper_no_app_test_impl)

# -- Analysis tests reading FlutterBundleInfo from platform rules --------------

def _assert_version_kind(env, value, want_kind, want_text):
    if want_kind == "none":
        asserts.equals(env, None, value)
    elif want_kind == "file":
        asserts.true(env, type(value) == "File", "expected File version, got %s (%r)" % (type(value), value))
    elif want_kind == "str":
        asserts.equals(env, "string", type(value), "expected string version, got %s (%r)" % (type(value), value))
        asserts.equals(env, want_text, value)
    else:
        fail("Unknown want_kind: %s" % want_kind)

def _bundle_info_check_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(env, FlutterBundleInfo in target, "Expected FlutterBundleInfo on %s" % target.label)
    info = target[FlutterBundleInfo]

    asserts.equals(env, ctx.attr.expected_platform, info.platform)
    asserts.equals(env, ctx.attr.expected_mode, info.mode)
    asserts.true(env, info.bundle != None, "Expected non-None bundle File")
    if ctx.attr.expected_bundle_suffix:
        asserts.true(
            env,
            info.bundle.basename.endswith(ctx.attr.expected_bundle_suffix),
            "Expected bundle ending with %r, got %r" % (ctx.attr.expected_bundle_suffix, info.bundle.basename),
        )
    if ctx.attr.expected_is_directory:
        asserts.true(env, info.bundle.is_directory, "Expected directory File bundle, got %s" % info.bundle)

    expected_exec = ctx.attr.expected_executable_path if ctx.attr.has_executable_path else None
    asserts.equals(env, expected_exec, info.executable_path)

    expected_app_name = ctx.attr.expected_app_name if ctx.attr.has_app_name else None
    asserts.equals(env, expected_app_name, info.app_name)

    expected_app_id = ctx.attr.expected_application_id if ctx.attr.has_application_id else None
    asserts.equals(env, expected_app_id, info.application_id)

    _assert_version_kind(env, info.build_name, ctx.attr.expected_build_name_kind, ctx.attr.expected_build_name)
    _assert_version_kind(env, info.build_number, ctx.attr.expected_build_number_kind, ctx.attr.expected_build_number)

    symbols = info.symbols.to_list()
    asserts.equals(env, ctx.attr.expected_symbols_count, len(symbols), "symbols: %s" % symbols)
    for suffix in ctx.attr.expected_symbol_suffixes:
        asserts.true(
            env,
            [s for s in symbols if s.basename.endswith(suffix)],
            "Missing symbol suffix %r in %s" % (suffix, [s.basename for s in symbols]),
        )

    if ctx.attr.expect_application:
        asserts.true(env, info.application != None, "Expected non-None FlutterApplicationInfo")
        if ctx.attr.expected_target_cpu:
            asserts.equals(env, ctx.attr.expected_target_cpu, info.application.target_cpu)
    else:
        asserts.equals(env, None, info.application)

    if ctx.attr.expect_apple_bundle_unchanged:
        asserts.true(env, AppleBundleInfo in target or FlutterBundleInfo in target)

    return analysistest.end(env)

_COMMON_CHECK_ATTRS = {
    "expect_apple_bundle_unchanged": attr.bool(default = False),
    "expect_application": attr.bool(default = True),
    "expected_app_name": attr.string(default = ""),
    "expected_application_id": attr.string(default = ""),
    "expected_build_name": attr.string(default = ""),
    "expected_build_name_kind": attr.string(default = "file"),
    "expected_build_number": attr.string(default = ""),
    "expected_build_number_kind": attr.string(default = "file"),
    "expected_bundle_suffix": attr.string(default = ""),
    "expected_executable_path": attr.string(default = ""),
    "expected_is_directory": attr.bool(default = False),
    "expected_mode": attr.string(mandatory = True),
    "expected_platform": attr.string(mandatory = True),
    "expected_symbol_suffixes": attr.string_list(default = []),
    "expected_symbols_count": attr.int(default = 0),
    "expected_target_cpu": attr.string(default = ""),
    "has_app_name": attr.bool(default = True),
    "has_application_id": attr.bool(default = False),
    "has_executable_path": attr.bool(default = False),
}

_linux_dbg_test = analysistest.make(
    _bundle_info_check_impl,
    attrs = _COMMON_CHECK_ATTRS,
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        _PROFILE_FLAG: False,
    },
)

_linux_release_test = analysistest.make(
    _bundle_info_check_impl,
    attrs = _COMMON_CHECK_ATTRS,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        _PROFILE_FLAG: False,
    },
)

_windows_release_test = analysistest.make(
    _bundle_info_check_impl,
    attrs = _COMMON_CHECK_ATTRS,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:platforms": str(Label("//flutter/platforms:windows_x64")),
        _PROFILE_FLAG: False,
    },
)

_web_dbg_test = analysistest.make(
    _bundle_info_check_impl,
    attrs = _COMMON_CHECK_ATTRS,
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        _PROFILE_FLAG: False,
    },
)

_web_release_flags_test = analysistest.make(
    _bundle_info_check_impl,
    attrs = _COMMON_CHECK_ATTRS,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
        _BUILD_NAME_FLAG: "4.5.6",
        _BUILD_NUMBER_FLAG: "42",
        _PROFILE_FLAG: False,
    },
)

_android_release_test = analysistest.make(
    _bundle_info_check_impl,
    attrs = _COMMON_CHECK_ATTRS,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
        _PROFILE_FLAG: False,
    },
)

_android_profile_test = analysistest.make(
    _bundle_info_check_impl,
    attrs = _COMMON_CHECK_ATTRS,
    config_settings = {
        "//command_line_option:compilation_mode": "opt",
        _PROFILE_FLAG: True,
    },
)

_IOS_DEVICE_RELEASE = {
    "//command_line_option:apple_generate_dsym": True,
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
    "//command_line_option:ios_multi_cpus": ["arm64"],
    "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
    "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
    _PROFILE_FLAG: False,
}

_ios_bundle_info_test = analysistest.make(
    _bundle_info_check_impl,
    attrs = _COMMON_CHECK_ATTRS,
    config_settings = _IOS_DEVICE_RELEASE,
)

_MACOS_RELEASE = {
    "//command_line_option:apple_generate_dsym": True,
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
    "//command_line_option:macos_cpus": ["arm64"],
    "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
    "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
    _PROFILE_FLAG: False,
}

_macos_bundle_info_test = analysistest.make(
    _bundle_info_check_impl,
    attrs = _COMMON_CHECK_ATTRS,
    config_settings = _MACOS_RELEASE,
)

def bundle_info_test_suite(name):
    """Declares unit and per-platform analysis tests for `FlutterBundleInfo`.

    Args:
      name: Name of the aggregated `test_suite`.
    """
    tests = []

    # 1. Helper unit tests.
    small_unittest_suite(
        name + "_unit",
        _make_helper_defaults_test,
        _make_helper_no_app_test,
    )
    tests.append(name + "_unit")

    # 2. Linux (debug with version_file, release with string version + symbols + passthrough).
    _fake_runner(name = name + "_linux_runner", tags = ["manual"])
    _fake_bundle_app(
        name = name + "_linux_app_ver_file",
        package_name = "linux_pkg",
        target_os = "linux",
        target_cpu = "x64",
        with_version_file = True,
        tags = ["manual"],
    )
    flutter_linux_bundle_rule(
        name = name + "_linux_dbg_bundle",
        app_name = "LinuxDbgApp",
        application = ":" + name + "_linux_app_ver_file",
        application_id = "com.example.linuxdbg",
        runner = ":" + name + "_linux_runner",
        tags = ["manual"],
    )
    _linux_dbg_test(
        name = name + "_linux_dbg",
        target_under_test = ":" + name + "_linux_dbg_bundle",
        expected_platform = "linux",
        expected_mode = "debug",
        expected_bundle_suffix = "LinuxDbgApp",
        expected_is_directory = True,
        has_executable_path = True,
        expected_executable_path = "LinuxDbgApp",
        expected_app_name = "LinuxDbgApp",
        has_application_id = True,
        expected_application_id = "com.example.linuxdbg",
        expected_build_name_kind = "file",
        expected_build_number_kind = "file",
    )
    tests.append(name + "_linux_dbg")

    _fake_bundle_app(
        name = name + "_linux_app_override",
        package_name = "linux_pkg",
        target_os = "linux",
        target_cpu = "x64",
        build_name_override = "3.1.0",
        build_number_override = "99",
        with_symbols = True,
        tags = ["manual"],
    )
    flutter_linux_bundle_rule(
        name = name + "_linux_rel_bundle",
        app_name = "LinuxRelApp",
        application = ":" + name + "_linux_app_override",
        application_id = "com.example.linuxrel",
        runner = ":" + name + "_linux_runner",
        tags = ["manual"],
    )
    _linux_release_test(
        name = name + "_linux_release",
        target_under_test = ":" + name + "_linux_rel_bundle",
        expected_platform = "linux",
        expected_mode = "release",
        expected_bundle_suffix = "LinuxRelApp",
        expected_is_directory = True,
        has_executable_path = True,
        expected_executable_path = "LinuxRelApp",
        expected_app_name = "LinuxRelApp",
        has_application_id = True,
        expected_application_id = "com.example.linuxrel",
        expected_build_name_kind = "str",
        expected_build_name = "3.1.0",
        expected_build_number_kind = "str",
        expected_build_number = "99",
        expected_symbols_count = 1,
        expected_symbol_suffixes = [".symbols"],
    )
    tests.append(name + "_linux_release")

    # Pass-through check for flutter_bundle_info on a target that already provides FlutterBundleInfo.
    flutter_bundle_info(
        name = name + "_linux_passthrough_adapter",
        app = ":" + name + "_linux_rel_bundle",
        tags = ["manual"],
    )
    _linux_release_test(
        name = name + "_linux_passthrough",
        target_under_test = ":" + name + "_linux_passthrough_adapter",
        expected_platform = "linux",
        expected_mode = "release",
        expected_bundle_suffix = "LinuxRelApp",
        expected_is_directory = True,
        has_executable_path = True,
        expected_executable_path = "LinuxRelApp",
        expected_app_name = "LinuxRelApp",
        has_application_id = True,
        expected_application_id = "com.example.linuxrel",
        expected_build_name_kind = "str",
        expected_build_name = "3.1.0",
        expected_build_number_kind = "str",
        expected_build_number = "99",
        expected_symbols_count = 1,
        expected_symbol_suffixes = [".symbols"],
    )
    tests.append(name + "_linux_passthrough")

    # 3. Windows.
    _fake_runner(name = name + "_windows_runner", windows = True, tags = ["manual"])
    _fake_bundle_app(
        name = name + "_windows_app",
        package_name = "win_pkg",
        target_os = "windows",
        target_cpu = "x64",
        build_name_override = "1.0.0",
        build_number_override = "7",
        with_symbols = True,
        tags = ["manual"],
    )
    flutter_windows_bundle_rule(
        name = name + "_windows_rel_bundle",
        app_name = "WinApp",
        application = ":" + name + "_windows_app",
        runner = ":" + name + "_windows_runner",
        tags = ["manual"],
    )
    _windows_release_test(
        name = name + "_windows_release",
        target_under_test = ":" + name + "_windows_rel_bundle",
        expected_platform = "windows",
        expected_mode = "release",
        expected_bundle_suffix = "WinApp",
        expected_is_directory = True,
        has_executable_path = True,
        expected_executable_path = "WinApp.exe",
        expected_app_name = "WinApp",
        has_application_id = False,
        expected_build_name_kind = "str",
        expected_build_name = "1.0.0",
        expected_build_number_kind = "str",
        expected_build_number = "7",
        expected_symbols_count = 1,
        expected_symbol_suffixes = [".symbols"],
    )
    tests.append(name + "_windows_release")

    # 4. Web (debug with pubspec version File, release with flags override).
    write_file(
        name = name + "_web_pubspec",
        out = name + "_web_pubspec.yaml",
        content = ["name: web_bundle_pkg", "version: 2.0.0+10", "environment:", "  sdk: ^3.13.0", ""],
        tags = ["manual"],
    )
    flutter_web_bundle(
        name = name + "_web_bundle_target",
        main = "web_fixture_main.dart",
        package_name = "web_bundle_pkg",
        pubspec = ":" + name + "_web_pubspec",
        tags = ["manual"],
    )
    _web_dbg_test(
        name = name + "_web_dbg",
        target_under_test = ":" + name + "_web_bundle_target",
        expected_platform = "web",
        expected_mode = "debug",
        expected_is_directory = True,
        has_executable_path = False,
        expected_app_name = "web_bundle_pkg",
        has_application_id = False,
        expected_build_name_kind = "file",
        expected_build_number_kind = "file",
        expect_application = False,
    )
    _web_release_flags_test(
        name = name + "_web_release_flags",
        target_under_test = ":" + name + "_web_bundle_target",
        expected_platform = "web",
        expected_mode = "release",
        expected_is_directory = True,
        has_executable_path = False,
        expected_app_name = "web_bundle_pkg",
        has_application_id = False,
        expected_build_name_kind = "str",
        expected_build_name = "4.5.6",
        expected_build_number_kind = "str",
        expected_build_number = "42",
        expect_application = False,
    )
    tests.extend([name + "_web_dbg", name + "_web_release_flags"])

    # 5. Android APK, per-ABI APKs, AAB, and AAR.
    _fake_file(name = name + "_fake_res", filename = name + "_res.ap_", tags = ["manual"])
    _fake_file(name = name + "_fake_proto_res", filename = name + "_res.pb.apk", tags = ["manual"])
    _fake_file(name = name + "_fake_sym_zip", filename = name + "_native_syms.zip", tags = ["manual"])
    _fake_bundle_app(
        name = name + "_android_arm64_app",
        package_name = "android_pkg",
        target_os = "android",
        target_cpu = "arm64",
        with_symbols = True,
        with_version_file = True,
        tags = ["manual"],
    )
    _fake_bundle_app(
        name = name + "_android_x64_app",
        package_name = "android_pkg",
        target_os = "android",
        target_cpu = "x64",
        with_symbols = True,
        with_version_file = True,
        tags = ["manual"],
    )
    flutter_android_bundle(
        name = name + "_android_bundle_arm64",
        android_abi = "arm64-v8a",
        application = ":" + name + "_android_arm64_app",
        tags = ["manual"],
    )
    flutter_android_bundle(
        name = name + "_android_bundle_x64",
        android_abi = "x86_64",
        application = ":" + name + "_android_x64_app",
        tags = ["manual"],
    )
    rdf_apk(
        name = name + "_android_apk_arm64",
        abis = ["arm64-v8a"],
        application_id = "com.example.android.arm64",
        flutter_bundles = [":" + name + "_android_bundle_arm64"],
        flutter_mode = "release",
        min_sdk = 24,
        release = True,
        resources = [":" + name + "_fake_res"],
        signing = "none",
        tool = "@rules_flutter_tools//:android_bundle",
        tags = ["manual"],
    )
    rdf_apk(
        name = name + "_android_apk_x64",
        abis = ["x86_64"],
        application_id = "com.example.android.x64",
        flutter_bundles = [":" + name + "_android_bundle_x64"],
        flutter_mode = "release",
        min_sdk = 24,
        release = True,
        resources = [":" + name + "_fake_res"],
        signing = "none",
        tool = "@rules_flutter_tools//:android_bundle",
        tags = ["manual"],
    )
    _android_release_test(
        name = name + "_android_per_abi_arm64",
        target_under_test = ":" + name + "_android_apk_arm64",
        expected_platform = "android",
        expected_mode = "release",
        expected_bundle_suffix = ".apk",
        has_executable_path = False,
        expected_app_name = "android_pkg",
        has_application_id = True,
        expected_application_id = "com.example.android.arm64",
        expected_build_name_kind = "file",
        expected_build_number_kind = "file",
        expected_symbols_count = 1,
        expected_symbol_suffixes = ["_android_arm64_app.symbols"],
        expected_target_cpu = "arm64",
    )
    _android_release_test(
        name = name + "_android_per_abi_x64",
        target_under_test = ":" + name + "_android_apk_x64",
        expected_platform = "android",
        expected_mode = "release",
        expected_bundle_suffix = ".apk",
        has_executable_path = False,
        expected_app_name = "android_pkg",
        has_application_id = True,
        expected_application_id = "com.example.android.x64",
        expected_build_name_kind = "file",
        expected_build_number_kind = "file",
        expected_symbols_count = 1,
        expected_symbol_suffixes = ["_android_x64_app.symbols"],
        expected_target_cpu = "x64",
    )
    tests.extend([name + "_android_per_abi_arm64", name + "_android_per_abi_x64"])

    rdf_bundle(
        name = name + "_android_aab",
        application_id = "com.example.android.aab",
        flutter_bundles = [
            ":" + name + "_android_bundle_arm64",
            ":" + name + "_android_bundle_x64",
        ],
        flutter_mode = "release",
        min_sdk = 24,
        resources = ":" + name + "_fake_proto_res",
        signing = "none",
        symbols = [":" + name + "_fake_sym_zip"],
        tool = "@rules_flutter_tools//:android_bundle",
        tags = ["manual"],
    )
    _android_release_test(
        name = name + "_android_aab_check",
        target_under_test = ":" + name + "_android_aab",
        expected_platform = "android",
        expected_mode = "release",
        expected_bundle_suffix = ".aab",
        has_executable_path = False,
        expected_app_name = "android_pkg",
        has_application_id = True,
        expected_application_id = "com.example.android.aab",
        expected_build_name_kind = "file",
        expected_build_number_kind = "file",
        expected_symbols_count = 3,
        expected_symbol_suffixes = ["_native_syms.zip", "_android_arm64_app.symbols", "_android_x64_app.symbols"],
    )
    tests.append(name + "_android_aab_check")

    _fake_bundle_app(
        name = name + "_android_aar_app",
        package_name = "aar_pkg",
        target_os = "android",
        target_cpu = "arm64",
        profile = True,
        build_name_override = "5.0.0",
        build_number_override = "50",
        with_symbols = True,
        tags = ["manual"],
    )
    flutter_android_aar(
        name = name + "_android_aar_target",
        android_abi = "arm64-v8a",
        android_package = "com.example.module.aar",
        application = ":" + name + "_android_aar_app",
        tags = ["manual"],
    )
    _android_profile_test(
        name = name + "_android_aar_check",
        target_under_test = ":" + name + "_android_aar_target",
        expected_platform = "android",
        expected_mode = "profile",
        expected_bundle_suffix = ".aar",
        has_executable_path = False,
        expected_app_name = "aar_pkg",
        has_application_id = True,
        expected_application_id = "com.example.module.aar",
        expected_build_name_kind = "str",
        expected_build_name = "5.0.0",
        expected_build_number_kind = "str",
        expected_build_number = "50",
        expected_symbols_count = 1,
        expected_symbol_suffixes = [".symbols"],
    )
    tests.append(name + "_android_aar_check")

    # 6. iOS & macOS via flutter_bundle_info(name, app).
    native.genrule(
        name = name + "_fake_profile",
        outs = [name + "_fake.mobileprovision"],
        cmd = "echo fake > $@",
        tags = ["manual"],
    )
    _fake_bundle_app(
        name = name + "_ios_app_src",
        package_name = "ios_pkg",
        target_os = "ios",
        target_cpu = "arm64",
        with_symbols = True,
        with_version_file = True,
        tags = ["manual"],
    )
    flutter_ios_app(
        name = name + "_ios_app",
        app_icons = [],
        app_name = "BundleIosApp",
        application = ":" + name + "_ios_app_src",
        bundle_id = "com.example.bundleinfo.ios",
        entitlements = False,
        info_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist",
        provisioning_profile = ":" + name + "_fake_profile",
        srcs = [
            "@rules_flutter//flutter/private/runners/ios:AppDelegate.swift",
            "@rules_flutter//flutter/private/runners/ios:SceneDelegate.swift",
        ],
        tags = ["manual"],
    )
    flutter_bundle_info(
        name = name + "_ios_bundle_info",
        app = ":" + name + "_ios_app",
        tags = ["manual"],
    )
    _ios_bundle_info_test(
        name = name + "_ios_check",
        target_under_test = ":" + name + "_ios_bundle_info",
        expected_platform = "ios",
        expected_mode = "release",
        expected_bundle_suffix = ".ipa",
        has_executable_path = True,
        expected_executable_path = "Payload/BundleIosApp.app/BundleIosApp",
        expected_app_name = "BundleIosApp",
        has_application_id = True,
        expected_application_id = "com.example.bundleinfo.ios",
        expected_build_name_kind = "file",
        expected_build_number_kind = "file",
        expected_symbols_count = 4,
        expected_symbol_suffixes = [".symbols", ".app.dSYM", "App.framework.dSYM", "Flutter.framework.dSYM"],
        expected_target_cpu = "arm64",
    )
    tests.append(name + "_ios_check")

    _fake_bundle_app(
        name = name + "_macos_app_src",
        package_name = "macos_pkg",
        target_os = "macos",
        target_cpu = "arm64",
        build_name_override = "8.0.0",
        build_number_override = "80",
        with_symbols = True,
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
        app_name = "BundleMacApp",
        application = ":" + name + "_macos_app_src",
        bundle_id = "com.example.bundleinfo.macos",
        entitlements = ":" + name + "_macos_entitlements",
        info_plist = "@rules_flutter//flutter/private/runners/macos:Info.plist",
        menu_xib = "@rules_flutter//flutter/private/runners/macos:MainMenu.xib",
        srcs = [
            "@rules_flutter//flutter/private/runners/macos:AppDelegate.swift",
            "@rules_flutter//flutter/private/runners/macos:MainFlutterWindow.swift",
        ],
        tags = ["manual"],
    )
    flutter_bundle_info(
        name = name + "_macos_bundle_info",
        app = ":" + name + "_macos_app",
        tags = ["manual"],
    )
    _macos_bundle_info_test(
        name = name + "_macos_check",
        target_under_test = ":" + name + "_macos_bundle_info",
        expected_platform = "macos",
        expected_mode = "release",
        expected_bundle_suffix = ".zip",
        has_executable_path = True,
        expected_executable_path = "BundleMacApp.app/Contents/MacOS/BundleMacApp",
        expected_app_name = "BundleMacApp",
        has_application_id = True,
        expected_application_id = "com.example.bundleinfo.macos",
        expected_build_name_kind = "str",
        expected_build_name = "8.0.0",
        expected_build_number_kind = "str",
        expected_build_number = "80",
        expected_symbols_count = 2,
        expected_symbol_suffixes = [".symbols", ".app.dSYM"],
        expected_target_cpu = "arm64",
    )
    tests.append(name + "_macos_check")

    native.test_suite(
        name = name,
        tests = [":" + t for t in tests],
    )
