"""Analysis, integration, and drift tests for desktop plugin registrants (#454)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_dart//dart:defs.bzl", "dart_test")
load("//flutter:defs.bzl", "flutter_integration_test")
load("//flutter:linux.bzl", "flutter_linux_app", "flutter_linux_registrant_gen")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter:windows.bzl", "flutter_windows_registrant_gen")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:flutter_linux_registrant.bzl", "flutter_linux_registrant_check")

visibility(["//flutter/tests/..."])

_FIXTURE_PKG = "//flutter/tests/desktop_registrant_fixture"

_LINUX_CONFIG = {
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
}

_WINDOWS_CONFIG = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:platforms": str(Label("//flutter/platforms:windows_x64")),
}

def _registrant_default_outputs_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    short_paths = sorted([f.short_path for f in tut[DefaultInfo].files.to_list()])
    expected_prefix = "%s/%s/flutter/" % (tut.label.package, tut.label.name)
    asserts.equals(
        env,
        [
            expected_prefix + "generated_plugin_registrant.cc",
            expected_prefix + "generated_plugin_registrant.h",
        ],
        short_paths,
    )
    actions = analysistest.target_actions(env)
    asserts.true(env, any([a.mnemonic == "FileWrite" for a in actions]), "expected FileWrite action")
    return analysistest.end(env)

_linux_registrant_outputs_test = analysistest.make(
    _registrant_default_outputs_test_impl,
    config_settings = _LINUX_CONFIG,
)

_windows_registrant_outputs_test = analysistest.make(
    _registrant_default_outputs_test_impl,
    config_settings = _WINDOWS_CONFIG,
)

def _runner_uses_generated_registrant_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    cpp_actions = [a for a in actions if a.mnemonic == "CppCompile"]
    asserts.true(env, len(cpp_actions) > 0, "expected CppCompile actions on runner")

    all_inputs = []
    all_argv = []
    for a in cpp_actions:
        for f in a.inputs.to_list():
            all_inputs.append(f.short_path)
        all_argv.extend(a.argv)

    reg_suffix = ctx.attr.registrant_name + "/flutter/generated_plugin_registrant"
    asserts.true(
        env,
        any([p.endswith(reg_suffix + ".cc") for p in all_inputs]),
        "runner CppCompile must read generated registrant .cc (%s), got %s" % (reg_suffix, all_inputs),
    )
    asserts.true(
        env,
        any([p.endswith(reg_suffix + ".h") for p in all_inputs]),
        "runner CppCompile must read generated registrant .h (%s), got %s" % (reg_suffix, all_inputs),
    )
    asserts.false(
        env,
        any([p.endswith(ctx.attr.committed_cc_suffix) for p in all_inputs]),
        "runner CppCompile must omit committed %s, got %s" % (ctx.attr.committed_cc_suffix, all_inputs),
    )
    asserts.false(
        env,
        any([p.endswith(ctx.attr.committed_h_suffix) for p in all_inputs]),
        "runner CppCompile must omit committed %s, got %s" % (ctx.attr.committed_h_suffix, all_inputs),
    )

    # `<target>/` must be on the include path (-I) for `#include "flutter/generated_plugin_registrant.h"`.
    expected_inc_suffix = "/" + ctx.attr.registrant_name
    asserts.true(
        env,
        any([arg.endswith(expected_inc_suffix) for arg in all_argv]),
        "runner CppCompile argv must include %s, got %s" % (expected_inc_suffix, all_argv),
    )
    return analysistest.end(env)

_linux_runner_generated_test = analysistest.make(
    _runner_uses_generated_registrant_test_impl,
    attrs = {
        "registrant_name": attr.string(mandatory = True),
        "committed_cc_suffix": attr.string(mandatory = True),
        "committed_h_suffix": attr.string(mandatory = True),
    },
    config_settings = _LINUX_CONFIG,
)

_windows_runner_generated_test = analysistest.make(
    _runner_uses_generated_registrant_test_impl,
    attrs = {
        "registrant_name": attr.string(mandatory = True),
        "committed_cc_suffix": attr.string(mandatory = True),
        "committed_h_suffix": attr.string(mandatory = True),
    },
    config_settings = _WINDOWS_CONFIG,
)

def _opt_out_check_action_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    check_actions = [a for a in actions if a.mnemonic == ctx.attr.expected_mnemonic]
    asserts.equals(
        env,
        1,
        len(check_actions),
        "expected %s action, got %s" % (ctx.attr.expected_mnemonic, [a.mnemonic for a in actions]),
    )
    tut = analysistest.target_under_test(env)
    short_paths = [f.short_path for f in tut[DefaultInfo].files.to_list()]
    asserts.true(
        env,
        any([p.endswith(ctx.attr.committed_cc_suffix) for p in short_paths]),
        "opt-out must retain committed .cc, got %s" % short_paths,
    )
    asserts.true(
        env,
        any([p.endswith(".registrant_checked") for p in short_paths]),
        "opt-out must expose check stamp, got %s" % short_paths,
    )
    return analysistest.end(env)

_linux_opt_out_check_test = analysistest.make(
    _opt_out_check_action_test_impl,
    attrs = {
        "expected_mnemonic": attr.string(mandatory = True),
        "committed_cc_suffix": attr.string(mandatory = True),
    },
    config_settings = _LINUX_CONFIG,
)

_windows_opt_out_check_test = analysistest.make(
    _opt_out_check_action_test_impl,
    attrs = {
        "expected_mnemonic": attr.string(mandatory = True),
        "committed_cc_suffix": attr.string(mandatory = True),
    },
    config_settings = _WINDOWS_CONFIG,
)

def _opt_out_runner_wires_stamp_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    cpp_actions = [a for a in actions if a.mnemonic == "CppCompile"]
    asserts.true(env, len(cpp_actions) > 0, "expected CppCompile actions on runner")
    all_inputs = [f.short_path for a in cpp_actions for f in a.inputs.to_list()]
    asserts.true(
        env,
        any([p.endswith(ctx.attr.committed_cc_suffix) for p in all_inputs]),
        "opt-out runner must compile committed .cc, got %s" % all_inputs,
    )
    asserts.true(
        env,
        any([p.endswith(".registrant_checked") for p in all_inputs]),
        "opt-out runner must depend on registrant check stamp, got %s" % all_inputs,
    )
    return analysistest.end(env)

_linux_opt_out_runner_test = analysistest.make(
    _opt_out_runner_wires_stamp_test_impl,
    attrs = {"committed_cc_suffix": attr.string(mandatory = True)},
    config_settings = _LINUX_CONFIG,
)

_windows_opt_out_runner_test = analysistest.make(
    _opt_out_runner_wires_stamp_test_impl,
    attrs = {"committed_cc_suffix": attr.string(mandatory = True)},
    config_settings = _WINDOWS_CONFIG,
)

def _check_missing_pair_fails_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "expected one .cc and one .h registrant file")
    return analysistest.end(env)

_check_missing_pair_fails_test = analysistest.make(
    _check_missing_pair_fails_test_impl,
    expect_failure = True,
    config_settings = _LINUX_CONFIG,
)

def _linux_it_plugin_registrant_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    cpp_actions = [a for a in actions if a.mnemonic == "CppCompile"]
    asserts.true(env, len(cpp_actions) > 0, "expected CppCompile in Linux integration test")

    all_inputs = [f.short_path for a in cpp_actions for f in a.inputs.to_list()]
    all_argv = [arg for a in cpp_actions for arg in a.argv]
    reg_suffix = ctx.attr.target_name + "_registrant/flutter/generated_plugin_registrant"
    asserts.true(
        env,
        any([p.endswith(reg_suffix + ".cc") for p in all_inputs]),
        "integration test CppCompile must read %s.cc, got %s" % (reg_suffix, all_inputs),
    )
    asserts.true(
        env,
        any([p.endswith(reg_suffix + ".h") for p in all_inputs]),
        "integration test CppCompile must read %s.h, got %s" % (reg_suffix, all_inputs),
    )
    asserts.true(
        env,
        any([arg.endswith("/" + ctx.attr.target_name + "_registrant") for arg in all_argv]),
        "integration test CppCompile must put <target>_registrant/ on include path, got %s" % all_argv,
    )
    file_writes = [a for a in actions if a.mnemonic == "FileWrite" and any([o.short_path.endswith(reg_suffix + ".cc") for o in a.outputs.to_list()])]
    asserts.equals(env, 1, len(file_writes), "expected FileWrite for integration test registrant .cc")
    asserts.true(
        env,
        "it_alpha_plugin_register_with_registrar(" in file_writes[0].content,
        "expected plugin registration in %s" % file_writes[0].content,
    )
    return analysistest.end(env)

_linux_it_plugin_registrant_test = analysistest.make(
    _linux_it_plugin_registrant_test_impl,
    attrs = {"target_name": attr.string(mandatory = True)},
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        str(Label("//flutter:profile")): False,
    },
)

def _template_fake_app_impl(ctx):
    assets = ctx.actions.declare_directory(ctx.label.name + "_assets")
    ctx.actions.run_shell(outputs = [assets], command = "mkdir -p %s" % assets.path, toolchain = None)
    icu = ctx.actions.declare_file(ctx.label.name + "_icudtl.dat")
    ctx.actions.write(icu, "")
    aot = ctx.actions.declare_file(ctx.label.name + "_libapp.so")
    ctx.actions.write(aot, "")

    plugins = [
        struct(
            name = "zeta_plugin",
            platforms = {
                "linux": {"pluginClass": "ZetaPlugin"},
                "windows": {"pluginClass": "ZetaPlugin"},
            },
        ),
        struct(
            name = "alpha_plugin",
            platforms = {
                "linux": {"pluginClass": "AlphaPlugin"},
                "windows": {"pluginClass": "AlphaPlugin"},
            },
        ),
        struct(
            name = "ffi_only_plugin",
            platforms = {
                "linux": {"ffiPlugin": True},
                "windows": {"ffiPlugin": True},
            },
        ),
        struct(
            name = "middle_plugin",
            platforms = {
                "linux": {"pluginClass": "MiddlePlugin"},
                "windows": {"pluginClass": "MiddlePlugin"},
            },
        ),
    ]

    return [FlutterApplicationInfo(
        aot_output = aot,
        aot_strip = False,
        kernel_dill = None,
        is_debug = False,
        flutter_assets = assets,
        native_libs = [],
        bundled_code_assets = [],
        apple_privacy_manifests = depset(),
        plugins = plugins,
        apple_plugin_libraries = depset(),
        linux_plugin_libraries = depset(),
        windows_plugin_libraries = depset(),
        icu_data = icu,
    )]

_template_fake_app = rule(
    implementation = _template_fake_app_impl,
    doc = "Fake application with unsorted Linux/Windows plugins and an FFI-only plugin.",
)

def desktop_registrant_test_suite(name):
    """Declares desktop registrant analysis, integration, and drift tests.

    Args:
        name: Prefix for the test suite and its targets.
    """

    # 1. Default generated_registrant = True with committed files on Linux & Windows.
    _linux_registrant_outputs_test(
        name = name + "_linux_default_outputs",
        target_under_test = _FIXTURE_PKG + ":__linux_default_app_registrant",
    )
    _linux_runner_generated_test(
        name = name + "_linux_default_runner",
        target_under_test = _FIXTURE_PKG + ":__linux_default_app_runner",
        registrant_name = "__linux_default_app_registrant",
        committed_cc_suffix = "linux/flutter/generated_plugin_registrant.cc",
        committed_h_suffix = "linux/flutter/generated_plugin_registrant.h",
    )
    _windows_registrant_outputs_test(
        name = name + "_windows_default_outputs",
        target_under_test = _FIXTURE_PKG + ":__windows_default_app_registrant",
    )
    _windows_runner_generated_test(
        name = name + "_windows_default_runner",
        target_under_test = _FIXTURE_PKG + ":__windows_default_app_runner",
        registrant_name = "__windows_default_app_registrant",
        committed_cc_suffix = "windows/flutter/generated_plugin_registrant.cc",
        committed_h_suffix = "windows/flutter/generated_plugin_registrant.h",
        target_compatible_with = ["@platforms//os:windows"],
    )

    # 2. Template app (no committed linux/flutter files in //flutter/tests).
    _template_fake_app(
        name = name + "_template_app",
        tags = ["manual"],
    )
    flutter_linux_app(
        name = name + "_template_linux_app",
        application = ":" + name + "_template_app",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:linux"],
    )
    _linux_registrant_outputs_test(
        name = name + "_linux_template_outputs",
        target_under_test = ":__%s_template_linux_app_registrant" % name,
    )
    _linux_runner_generated_test(
        name = name + "_linux_template_runner",
        target_under_test = ":__%s_template_linux_app_runner" % name,
        registrant_name = "__%s_template_linux_app_registrant" % name,
        committed_cc_suffix = "linux/flutter/generated_plugin_registrant.cc",
        committed_h_suffix = "linux/flutter/generated_plugin_registrant.h",
    )

    # 3. generated_registrant = False check action wiring on Linux & Windows.
    _linux_opt_out_check_test(
        name = name + "_linux_opt_out_check",
        target_under_test = _FIXTURE_PKG + ":__linux_opt_out_matching_registrant",
        expected_mnemonic = "FlutterLinuxRegistrantCheck",
        committed_cc_suffix = "linux/flutter/generated_plugin_registrant.cc",
    )
    _linux_opt_out_runner_test(
        name = name + "_linux_opt_out_runner",
        target_under_test = _FIXTURE_PKG + ":__linux_opt_out_matching_runner",
        committed_cc_suffix = "linux/flutter/generated_plugin_registrant.cc",
    )
    _windows_opt_out_check_test(
        name = name + "_windows_opt_out_check",
        target_under_test = _FIXTURE_PKG + ":__windows_opt_out_matching_registrant",
        expected_mnemonic = "FlutterWindowsRegistrantCheck",
        committed_cc_suffix = "windows/flutter/generated_plugin_registrant.cc",
    )
    _windows_opt_out_runner_test(
        name = name + "_windows_opt_out_runner",
        target_under_test = _FIXTURE_PKG + ":__windows_opt_out_matching_runner",
        committed_cc_suffix = "windows/flutter/generated_plugin_registrant.cc",
        target_compatible_with = ["@platforms//os:windows"],
    )

    # 4. Check rule fails cleanly if committed pair is incomplete.
    flutter_linux_registrant_check(
        name = name + "_incomplete_check",
        application = ":" + name + "_template_app",
        srcs = [_FIXTURE_PKG + ":linux/flutter/generated_plugin_registrant.cc"],
        tags = ["manual"],
    )
    _check_missing_pair_fails_test(
        name = name + "_incomplete_check_fails",
        target_under_test = ":" + name + "_incomplete_check",
    )

    # 5. flutter_integration_test(platform = "linux") with a native plugin.
    flutter_integration_test(
        name = name + "_linux_it",
        package_name = "desktop_reg_it_fixture",
        platform = "linux",
        srcs = ["linux_integration_runner_fixture.dart"],
        deps = [
            _FIXTURE_PKG + "/it_plugin:it_alpha_plugin",
            "//flutter/tests/linux_integration_dep:flutter_test_dep",
        ],
        target_compatible_with = ["@platforms//os:linux"],
        tags = ["manual"],
    )
    _linux_it_plugin_registrant_test(
        name = name + "_linux_it_registrant",
        target_under_test = ":" + name + "_linux_it",
        target_name = name + "_linux_it",
    )

    # 6. Drift & ordering consistency test vs stock flutter_tools + check binary execution.
    flutter_linux_registrant_gen(
        name = name + "_drift_linux",
        application = ":" + name + "_template_app",
        tags = ["manual"],
    )
    flutter_windows_registrant_gen(
        name = name + "_drift_windows",
        application = ":" + name + "_template_app",
        tags = ["manual"],
    )
    dart_test(
        name = name + "_drift_test",
        size = "small",
        data = [
            "@flutter_dev_root//:flutter_plugins_dart",
            ":" + name + "_drift_linux",
            ":" + name + "_drift_windows",
            "//flutter/private/tools:desktop_registrant_check",
            _FIXTURE_PKG + ":linux/flutter/generated_plugin_registrant.cc",
            _FIXTURE_PKG + ":linux/flutter/generated_plugin_registrant.h",
            _FIXTURE_PKG + ":windows/flutter/generated_plugin_registrant.cc",
            _FIXTURE_PKG + ":windows/flutter/generated_plugin_registrant.h",
        ],
        env = {
            "FLUTTER_PLUGINS_DART": "$(rlocationpath @flutter_dev_root//:flutter_plugins_dart)",
            "LINUX_FILES": "$(rlocationpaths :%s_drift_linux)" % name,
            "WINDOWS_FILES": "$(rlocationpaths :%s_drift_windows)" % name,
            "CHECK_TOOL": "$(rlocationpath //flutter/private/tools:desktop_registrant_check)",
            "COMMITTED_LINUX_CC": "$(rlocationpath %s:linux/flutter/generated_plugin_registrant.cc)" % _FIXTURE_PKG,
            "COMMITTED_LINUX_H": "$(rlocationpath %s:linux/flutter/generated_plugin_registrant.h)" % _FIXTURE_PKG,
            "COMMITTED_WIN_CC": "$(rlocationpath %s:windows/flutter/generated_plugin_registrant.cc)" % _FIXTURE_PKG,
            "COMMITTED_WIN_H": "$(rlocationpath %s:windows/flutter/generated_plugin_registrant.h)" % _FIXTURE_PKG,
        },
        main = "desktop_registrant_drift_test.dart",
        target_compatible_with = HOST_COMPATIBLE,
        deps = [
            "@rules_dart//dart/runfiles",
            "@tool_deps//:test",
        ],
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_linux_default_outputs",
            ":" + name + "_linux_default_runner",
            ":" + name + "_windows_default_outputs",
            ":" + name + "_windows_default_runner",
            ":" + name + "_linux_template_outputs",
            ":" + name + "_linux_template_runner",
            ":" + name + "_linux_opt_out_check",
            ":" + name + "_linux_opt_out_runner",
            ":" + name + "_windows_opt_out_check",
            ":" + name + "_windows_opt_out_runner",
            ":" + name + "_incomplete_check_fails",
            ":" + name + "_linux_it_registrant",
            ":" + name + "_drift_test",
            _FIXTURE_PKG + ":linux_opt_out_matching_check_test",
        ],
    )
