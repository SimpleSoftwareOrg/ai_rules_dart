"""Unit and analysis tests for Linux plugin `deps` and `flutter.linux_pkg_config`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:defs.bzl", "flutter_application", "flutter_test")
load(
    "//flutter:linux.bzl",
    "flutter_linux_engine",
    "flutter_linux_registrant_gen",
    "flutter_linux_runner_lib_gen",
)
load("//flutter:providers.bzl", "FlutterInfo", "FlutterLinuxPluginInfo")
load("//flutter/private:flutter_linux_deb_repo.bzl", "validate_linux_deb_downloads")
load("//flutter/private:flutter_pub_package.bzl", "make_flutter_plugin_build_content")
load("//flutter/private:flutter_pub_scc_build.bzl", "make_scc_member_build_content")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_LINUX_X64 = {"//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64"))}
_LINUX_ARM64 = {"//command_line_option:platforms": str(Label("//flutter/platforms:linux_arm64"))}
_ANDROID_ARM64 = {"//command_line_option:platforms": str(Label("//flutter/platforms:android_arm64"))}

def _validate_linux_deb_downloads_test_impl(ctx):
    env = unittest.begin(ctx)
    for bundle, expected_pkgs in (
        ("libsecret", ["libsecret-1-0", "libsecret-1-dev"]),
        (
            "appindicator",
            [
                "libayatana-appindicator3-1",
                "libayatana-appindicator3-dev",
                "libayatana-indicator3-7",
                "libayatana-indicator3-dev",
                "libdbusmenu-glib4",
                "libdbusmenu-glib-dev",
            ],
        ),
    ):
        for arch, expected_deb_arch, expected_triple in (
            ("x64", "amd64", "x86_64-linux-gnu"),
            ("arm64", "arm64", "aarch64-linux-gnu"),
        ):
            spec = validate_linux_deb_downloads(bundle, arch)
            asserts.equals(env, expected_deb_arch, spec.deb_arch)
            asserts.equals(env, expected_triple, spec.triple)
            asserts.equals(env, expected_pkgs, [d.name for d in spec.debs])
            for d in spec.debs:
                asserts.true(
                    env,
                    d.url.startswith("https://snapshot.debian.org/"),
                    "Expected snapshot.debian.org URL, got: " + d.url,
                )
                asserts.equals(env, 64, len(d.sha256))
    return unittest.end(env)

def _build_gen_linux_plugin_content_test_impl(ctx):
    env = unittest.begin(ctx)
    content = make_flutter_plugin_build_content(
        name = "audioplayers_linux",
        deps = [],
        language_version = "3.4",
        plugin_platforms_json = '{"linux": {"pluginClass": "AudioplayersLinuxPlugin"}}',
        apple_macos_srcs_dirs = [],
        apple_ios_srcs_dirs = [],
        apple_macos_include_dirs = [],
        apple_ios_include_dirs = [],
        apple_macos_privacy_manifests = [],
        apple_ios_privacy_manifests = [],
        linux_src_dir = "linux",
        windows_src_dir = "",
        hub_name = "deps",
        linux_pkg_config_modules = ["libpulse", "libsecret-1"],
    )
    asserts.true(env, 'load("@deps//:desktop_libraries.bzl", "LINUX_PKG_CONFIG")' in content, content)
    asserts.true(env, 'load("@rules_flutter//flutter:linux.bzl", "flutter_linux_plugin_library")' in content, content)
    asserts.true(env, '"@platforms//os:linux": [' in content, content)
    asserts.true(env, 'LINUX_PKG_CONFIG["libpulse"],' in content, content)
    asserts.true(env, 'LINUX_PKG_CONFIG["libsecret-1"],' in content, content)
    asserts.true(env, '"//conditions:default": [],' in content, content)

    plain = make_flutter_plugin_build_content(
        name = "plain_linux",
        deps = [],
        language_version = "3.4",
        plugin_platforms_json = '{"linux": {"pluginClass": "PlainLinuxPlugin"}}',
        apple_macos_srcs_dirs = [],
        apple_ios_srcs_dirs = [],
        apple_macos_include_dirs = [],
        apple_ios_include_dirs = [],
        apple_macos_privacy_manifests = [],
        apple_ios_privacy_manifests = [],
        linux_src_dir = "linux",
        windows_src_dir = "",
        hub_name = "deps",
        linux_pkg_config_modules = [],
        linux_unsupported = ["missing libmissing-1"],
    )
    asserts.false(env, "desktop_libraries.bzl" in plain, plain)
    asserts.false(env, "LINUX_PKG_CONFIG" in plain, plain)
    asserts.true(env, "unsupported = [" in plain, plain)
    asserts.true(env, '"missing libmissing-1",' in plain, plain)
    asserts.true(env, '    includes = ["linux/include"],\n' in plain, plain)

    drop_content = make_flutter_plugin_build_content(
        name = "desktop_drop",
        deps = [],
        language_version = "3.4",
        plugin_platforms_json = '{"linux": {"pluginClass": "DesktopDropPlugin"}}',
        apple_macos_srcs_dirs = [],
        apple_ios_srcs_dirs = [],
        apple_macos_include_dirs = [],
        apple_ios_include_dirs = [],
        apple_macos_privacy_manifests = [],
        apple_ios_privacy_manifests = [],
        linux_src_dir = "linux",
        windows_src_dir = "",
        linux_outside_srcs = ["src/desktop_drop_ffi.cc"],
        linux_outside_hdr_dirs = ["src"],
        linux_extra_includes = ["src"],
    )
    asserts.true(env, '"src/desktop_drop_ffi.cc",' in drop_content, drop_content)
    asserts.true(env, '"src/**/*.h",' in drop_content, drop_content)
    asserts.true(env, 'includes = ["linux/include", "src"],' in drop_content, drop_content)

    cmake_only = make_flutter_plugin_build_content(
        name = "cmake_only",
        deps = [],
        language_version = "3.4",
        plugin_platforms_json = '{"linux": {"pluginClass": "CmakeOnlyPlugin"}}',
        apple_macos_srcs_dirs = [],
        apple_ios_srcs_dirs = [],
        apple_macos_include_dirs = [],
        apple_ios_include_dirs = [],
        apple_macos_privacy_manifests = [],
        apple_ios_privacy_manifests = [],
        linux_src_dir = "",
        windows_src_dir = "",
        linux_outside_srcs = ["src/only.cc"],
        linux_outside_hdr_dirs = ["src"],
        linux_extra_includes = ["src"],
    )
    asserts.true(env, 'load("@rules_flutter//flutter:linux.bzl", "flutter_linux_plugin_library")' in cmake_only, cmake_only)
    asserts.true(env, '":cmake_only_linux",' in cmake_only, cmake_only)
    asserts.true(env, 'srcs = [\n        "src/only.cc",\n    ],' in cmake_only, cmake_only)
    asserts.true(env, 'includes = ["linux/include", "src"],' in cmake_only, cmake_only)
    return unittest.end(env)

def _scc_gen_linux_plugin_content_test_impl(ctx):
    env = unittest.begin(ctx)
    content = make_scc_member_build_content(
        package_name = "printing",
        language_version = "3.4",
        plugin = struct(
            platforms_json = '{"linux": {"pluginClass": "PrintingPlugin"}}',
            defines = [],
            hook_error = "",
            link_hook = "",
            package_files = None,
            hub_name = "my_hub",
            windows_linkopts = [],
            windows_unsupported = [],
            linux_pkg_config_modules = ["gtk+-unix-print-3.0"],
            linux_unsupported = [],
        ),
        desktop = struct(linux = "linux", windows = ""),
    )
    asserts.true(env, 'load("@my_hub//:desktop_libraries.bzl", "LINUX_PKG_CONFIG")' in content, content)
    asserts.true(env, 'LINUX_PKG_CONFIG["gtk+-unix-print-3.0"],' in content, content)
    asserts.true(env, '"@platforms//os:linux": [' in content, content)
    return unittest.end(env)

def _plugin_lib_carries_cc_info_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[FlutterLinuxPluginInfo]
    asserts.true(env, info.cc_info != None, "Expected FlutterLinuxPluginInfo.cc_info to be populated")
    asserts.equals(env, ["CUSTOM_LINUX_PLUGIN_DEP=42"], info.cc_info.compilation_context.defines.to_list())
    asserts.true(
        env,
        len(info.cc_info.linking_context.linker_inputs.to_list()) > 0,
        "Expected linking_context to carry custom_cc_dep",
    )
    return analysistest.end(env)

def _linux_runner_wires_sysroot_and_custom_deps_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    compile_argv = []
    link_argv = []
    link_inputs = []
    for action in actions:
        if action.mnemonic == "CppCompile":
            compile_argv.extend(action.argv or [])
        elif action.mnemonic == "CppLink":
            link_argv.extend(action.argv or [])
            link_inputs.extend([f.basename for f in action.inputs.to_list()])
    joined_compile = " ".join(compile_argv)
    joined_link = " ".join(link_argv)
    asserts.true(env, "CUSTOM_LINUX_PLUGIN_DEP=42" in joined_compile, "Expected custom cc_library define in compile argv")
    asserts.true(env, "HAVE_AYATANA" in joined_compile, "Expected HAVE_AYATANA define in compile argv")
    asserts.true(env, "gtk-3.0/unix-print" in joined_compile, "Expected unix-print include path in compile argv")
    asserts.true(env, "pulse_include" in joined_compile, "Expected pulse_include path in compile argv")
    asserts.true(env, "epoxy_include" in joined_compile, "Expected epoxy_include path in compile argv")
    asserts.true(env, "libsecret_1_include" in joined_compile, "Expected libsecret_1_include path in compile argv")
    asserts.true(env, "ayatana_appindicator3_include" in joined_compile, "Expected ayatana_appindicator3_include path in compile argv")
    for token in compile_argv:
        asserts.false(
            env,
            token.endswith("/usr/include"),
            "Must never put raw sysroot /usr/include on -I/-isystem: %s" % token,
        )
    for token in link_argv:
        asserts.false(
            env,
            token.startswith("-L") and ("libsecret" in token or "appindicator" in token or "linux_sysroot" in token),
            "Must never add -L for unpacked deb/sysroot dirs: %s" % token,
        )
    asserts.true(env, "libpulse.so" in link_inputs, "Expected libpulse.so in link inputs: %r (argv=%s)" % (link_inputs, joined_link))
    asserts.true(env, "libepoxy.so" in link_inputs, "Expected libepoxy.so in link inputs: %r (argv=%s)" % (link_inputs, joined_link))
    asserts.true(env, "libsecret-1.so" in link_inputs, "Expected libsecret-1.so in link inputs: %r (argv=%s)" % (link_inputs, joined_link))
    asserts.true(env, "libayatana-appindicator3.so" in link_inputs, "Expected libayatana-appindicator3.so in link inputs: %r (argv=%s)" % (link_inputs, joined_link))
    asserts.true(env, "custom_cc_dep" in joined_link, "Expected custom_cc_dep in link argv")
    return analysistest.end(env)

def _android_drops_linux_libs_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, [], target[FlutterInfo].linux_plugin_libraries.to_list())
    return analysistest.end(env)

def _passes_analysis_test_impl(ctx):
    env = analysistest.begin(ctx)
    return analysistest.end(env)

def _drop_linux_runner_wires_outside_srcs_and_includes_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    compile_argv = []
    compile_inputs = []
    for action in actions:
        if action.mnemonic == "CppCompile":
            compile_argv.extend(action.argv or [])
            compile_inputs.extend([f.short_path for f in action.inputs.to_list()])
    joined_compile = " ".join(compile_argv)
    asserts.true(
        env,
        "-Iflutter/tests/linux_plugin_fixture/drop_plugin/src" in joined_compile,
        "Expected outside -I.../drop_plugin/src in compile argv: %s" % joined_compile,
    )
    asserts.true(
        env,
        any(["drop_plugin/src/desktop_drop_ffi.cc" in p for p in compile_inputs]),
        "Expected outside src/desktop_drop_ffi.cc in compile inputs: %r" % compile_inputs,
    )
    asserts.true(
        env,
        any(["drop_plugin/src/cmake_only_ffi.cc" in p for p in compile_inputs]),
        "Expected CMake-only src/cmake_only_ffi.cc in compile inputs: %r" % compile_inputs,
    )
    return analysistest.end(env)

def _linux_runner_unsupported_fails_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "unmapped_linux_pkg")
    asserts.expect_failure(env, "libmissing-1")
    asserts.expect_failure(env, "flutter.linux_pkg_config")
    return analysistest.end(env)

def _linux_registrant_exclude_unknown_fails_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "exclude_plugins")
    asserts.expect_failure(env, "implementing packages")
    asserts.expect_failure(env, "typo_plugin")
    asserts.expect_failure(env, "excl_linux_pkg")
    return analysistest.end(env)

_drop_linux_runner_wires_outside_srcs_and_includes_test = analysistest.make(
    _drop_linux_runner_wires_outside_srcs_and_includes_test_impl,
    config_settings = _LINUX_X64,
)
_build_gen_linux_plugin_content_test = unittest.make(_build_gen_linux_plugin_content_test_impl)
_scc_gen_linux_plugin_content_test = unittest.make(_scc_gen_linux_plugin_content_test_impl)
_validate_linux_deb_downloads_test = unittest.make(_validate_linux_deb_downloads_test_impl)
_plugin_lib_carries_cc_info_test = analysistest.make(
    _plugin_lib_carries_cc_info_test_impl,
    config_settings = _LINUX_X64,
)
_linux_runner_wires_sysroot_and_custom_deps_test = analysistest.make(
    _linux_runner_wires_sysroot_and_custom_deps_test_impl,
    config_settings = _LINUX_X64,
)
_android_drops_linux_libs_test = analysistest.make(
    _android_drops_linux_libs_test_impl,
    config_settings = _ANDROID_ARM64,
)
_linux_passes_analysis_test = analysistest.make(_passes_analysis_test_impl)
_linux_x64_passes_analysis_test = analysistest.make(
    _passes_analysis_test_impl,
    config_settings = _LINUX_X64,
)
_linux_arm64_passes_analysis_test = analysistest.make(
    _passes_analysis_test_impl,
    config_settings = _LINUX_ARM64,
)
_android_passes_analysis_test = analysistest.make(
    _passes_analysis_test_impl,
    config_settings = _ANDROID_ARM64,
)
_linux_runner_unsupported_fails_test = analysistest.make(
    _linux_runner_unsupported_fails_test_impl,
    expect_failure = True,
    config_settings = _LINUX_X64,
)
_linux_registrant_exclude_unknown_fails_test = analysistest.make(
    _linux_registrant_exclude_unknown_fails_test_impl,
    expect_failure = True,
    config_settings = _LINUX_X64,
)

def linux_plugin_libs_test_suite(name):
    """Defines unit and analysis tests for Linux plugin `deps` and `flutter.linux_pkg_config`.

    Args:
        name: Name of the generated Bazel `test_suite`.
    """
    unittest_suite_name = name + "_unit"
    small_unittest_suite(
        unittest_suite_name,
        _build_gen_linux_plugin_content_test,
        _scc_gen_linux_plugin_content_test,
        _validate_linux_deb_downloads_test,
    )

    bad_plugin = "//flutter/tests/linux_plugin_fixture/plugin:bad_linux_plugin"
    bad_app = name + "_bad_app"
    bad_test_dart = name + "_bad_test_dart"
    bad_widget_test = name + "_bad_widget_test"
    bad_linux_engine = name + "_bad_linux_engine"
    bad_linux_registrant = name + "_bad_linux_registrant"
    bad_linux_runner = name + "_bad_linux_runner"

    native.genrule(
        name = bad_test_dart,
        outs = [name + "_bad_plugin_test.dart"],
        cmd = "cat > $@ <<'EOF'\nimport 'package:flutter_test/flutter_test.dart';\nvoid main() {\n  test('loads', () {});\n}\nEOF\n",
        tags = ["manual"],
    )
    flutter_application(
        name = bad_app,
        main = "//flutter/tests/linux_plugin_fixture:lib/main.dart",
        package_name = "bad_linux_consumer",
        tags = ["manual"],
        deps = [bad_plugin],
    )
    flutter_test(
        name = bad_widget_test,
        main = ":" + bad_test_dart,
        package_name = "bad_linux_consumer",
        tags = ["manual"],
        deps = [
            bad_plugin,
            "//flutter/tests/flutter_test_analyze_fixture/fake_test_api",
        ],
    )
    flutter_linux_engine(
        name = bad_linux_engine,
        tags = ["manual"],
    )
    flutter_linux_registrant_gen(
        name = bad_linux_registrant,
        application = ":" + bad_app,
        tags = ["manual"],
    )
    flutter_linux_runner_lib_gen(
        name = bad_linux_runner,
        application = ":" + bad_app,
        engine = ":" + bad_linux_engine,
        registrant = ":" + bad_linux_registrant,
        tags = ["manual"],
    )
    excl_plugin = "//flutter/tests/linux_plugin_fixture/plugin:excl_linux_plugin"
    excl_app = name + "_excl_app"
    flutter_application(
        name = excl_app,
        main = "//flutter/tests/linux_plugin_fixture:lib/main.dart",
        package_name = "excl_linux_consumer",
        tags = ["manual"],
        deps = [excl_plugin],
    )
    flutter_linux_registrant_gen(
        name = name + "_bad_linux_registrant_excluded",
        application = ":" + excl_app,
        exclude_plugins = ["excl_linux_pkg"],
        tags = ["manual"],
    )
    flutter_linux_runner_lib_gen(
        name = name + "_bad_linux_runner_excluded",
        application = ":" + excl_app,
        engine = ":" + bad_linux_engine,
        exclude_plugins = ["excl_linux_pkg"],
        registrant = ":" + name + "_bad_linux_registrant_excluded",
        tags = ["manual"],
    )
    flutter_linux_registrant_gen(
        name = name + "_bad_linux_registrant_typo",
        application = ":" + excl_app,
        exclude_plugins = ["typo_plugin"],
        tags = ["manual"],
    )

    _plugin_lib_carries_cc_info_test(
        name = name + "_cc_info_carrier",
        target_compatible_with = ["@platforms//os:linux"],
        target_under_test = "//flutter/tests/linux_plugin_fixture/plugin:custom_plugin_lib",
    )
    _linux_runner_wires_sysroot_and_custom_deps_test(
        name = name + "_runner_wires_deps",
        target_compatible_with = ["@platforms//os:linux"],
        target_under_test = "//flutter/tests/linux_plugin_fixture:good_linux_runner",
    )
    _android_drops_linux_libs_test(
        name = name + "_android_drops_linux_libs",
        target_under_test = bad_plugin,
    )
    _linux_passes_analysis_test(
        name = name + "_flutter_test_linux_passes",
        target_under_test = ":" + bad_widget_test,
    )
    _android_passes_analysis_test(
        name = name + "_app_android_passes",
        target_under_test = ":" + bad_app,
    )
    _linux_runner_unsupported_fails_test(
        name = name + "_linux_runner_fails",
        target_compatible_with = ["@platforms//os:linux"],
        target_under_test = ":" + bad_linux_runner,
    )
    _linux_x64_passes_analysis_test(
        name = name + "_linux_runner_excluded_passes",
        target_compatible_with = ["@platforms//os:linux"],
        target_under_test = ":" + name + "_bad_linux_runner_excluded",
    )
    _linux_registrant_exclude_unknown_fails_test(
        name = name + "_linux_registrant_typo_fails",
        target_compatible_with = ["@platforms//os:linux"],
        target_under_test = ":" + name + "_bad_linux_registrant_typo",
    )
    _linux_arm64_passes_analysis_test(
        name = name + "_deb_probe_arm64_analysis",
        target_compatible_with = ["@platforms//os:linux"],
        target_under_test = "//flutter/tests/linux_plugin_fixture/plugin:sysroot_probe_bin",
    )

    _drop_linux_runner_wires_outside_srcs_and_includes_test(
        name = name + "_drop_runner_wires_outside",
        target_compatible_with = ["@platforms//os:linux"],
        target_under_test = "//flutter/tests/linux_plugin_fixture:drop_linux_runner",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + unittest_suite_name,
            ":" + name + "_cc_info_carrier",
            ":" + name + "_runner_wires_deps",
            ":" + name + "_drop_runner_wires_outside",
            ":" + name + "_android_drops_linux_libs",
            ":" + name + "_flutter_test_linux_passes",
            ":" + name + "_app_android_passes",
            ":" + name + "_linux_runner_fails",
            ":" + name + "_linux_runner_excluded_passes",
            ":" + name + "_linux_registrant_typo_fails",
            ":" + name + "_deb_probe_arm64_analysis",
        ],
    )
