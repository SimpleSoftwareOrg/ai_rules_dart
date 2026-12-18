"""Analysis tests for `//flutter/private/settings:plugins_from_model` configuration scoping.

Verifies two invariants together:
1. `plugins_from_model` stays out of `cfg = "exec"` (it has `scope = "target"`), so
   enabling it on an app (`flutter_ios_model_application` or a desktop/target
   transition) never splits exec configurations or builds `module_compiler`,
   `kernel_link`, `merge_plists`, `assets_tool`, or `flutter_pub_packages` a
   second time.
2. `flutter_pub_packages` (`pub_packages`) explicitly sets `plugins_from_model` on
   its `deps` edge (`_no_apple_libraries`), so hub packages still suppress
   `plugins_from_model_on` branches in exec configuration while app targets keep
   their target-configuration `select()` behavior across iOS, macOS, and Linux.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_dart//dart:providers.bzl", "DartInfo")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:utils.bzl", "DartDefinesInfo")
load("//flutter:defs.bzl", "flutter_application", "flutter_plugin", "flutter_pub_packages")
load("//flutter:providers.bzl", "FlutterApplePluginInfo", "FlutterApplicationInfo", "FlutterInfo", "FlutterLinuxPluginInfo", "FlutterWindowsPluginInfo")
load("//flutter/private:flutter_defines_files.bzl", "app_deps_transition", "app_modules_transition")
load("//flutter/private:flutter_ios_application.bzl", "flutter_ios_model_application")
load("//flutter/private:flutter_kernel_module.bzl", "FlutterKernelModuleInfo", "flutter_kernel_module_aspect")
load("//flutter/private:flutter_plist_merge.bzl", "flutter_plist_merge")

visibility(["//flutter/tests/..."])

_PLUGINS_FROM_MODEL = str(Label("//flutter/private/settings:plugins_from_model"))

_PkgProbeInfo = provider(
    doc = "Per-target configuration and plugin library observations.",
    fields = ["entries"],
)

def _pkg_probe_aspect_impl(target, ctx):
    entries = []
    if FlutterInfo in target:
        info = target[FlutterInfo]
        entries.append(struct(
            label = str(target.label),
            bin_dir = ctx.bin_dir.path,
            plugins_from_model = ctx.attr._plugins_from_model[BuildSettingInfo].value,
            apple_libs = tuple(sorted([e.label.name for e in info.apple_plugin_libraries.to_list()])),
            privacy_files = tuple(sorted([f.basename for f in info.apple_privacy_manifests.to_list()])),
            linux_libs = tuple(sorted([e.label.name for e in info.linux_plugin_libraries.to_list()])),
            windows_libs = tuple(sorted([e.label.name for e in info.windows_plugin_libraries.to_list()])),
        ))
    elif hasattr(ctx.rule.attr, "deps"):
        entries.append(struct(
            label = str(target.label),
            bin_dir = ctx.bin_dir.path,
            plugins_from_model = ctx.attr._plugins_from_model[BuildSettingInfo].value,
            apple_libs = (),
            privacy_files = (),
            linux_libs = (),
            windows_libs = (),
        ))
    transitive = [
        dep[_PkgProbeInfo].entries
        for dep in getattr(ctx.rule.attr, "deps", [])
        if _PkgProbeInfo in dep
    ]
    return [_PkgProbeInfo(entries = depset(entries, transitive = transitive))]

_pkg_probe_aspect = aspect(
    implementation = _pkg_probe_aspect_impl,
    attr_aspects = ["deps"],
    attrs = {
        "_plugins_from_model": attr.label(
            default = Label("//flutter/private/settings:plugins_from_model"),
            providers = [BuildSettingInfo],
        ),
    },
)

_ProbeInfo = provider(
    doc = "Tool paths and plugin observations for one application configuration.",
    fields = [
        "module_compiler_path",
        "assets_tool_path",
        "kernel_link_path",
        "merge_plists_path",
        "exec_tool_path",
        "kmods",
        "deps_entries",
        "module_entries",
        "pub_packages_entries",
    ],
)

def _probe_impl(ctx):
    sdk = ctx.toolchains["@rules_flutter//flutter:toolchain_type"].flutter_sdk_info
    kmods = depset(transitive = [
        dep[FlutterKernelModuleInfo].kernel_info.transitive_kmods
        for dep in ctx.attr.module_deps
    ]).to_list()
    deps_entries = {
        e.label: e
        for dep in ctx.attr.deps
        for e in dep[_PkgProbeInfo].entries.to_list()
    }
    module_entries = {
        e.label: e
        for dep in ctx.attr.module_deps
        for e in dep[_PkgProbeInfo].entries.to_list()
    }
    pub_entries = {
        e.label: e
        for e in ctx.attr.pub_packages[_PkgProbeInfo].entries.to_list()
    }
    return [_ProbeInfo(
        module_compiler_path = sdk.dart_module_compiler.path if sdk.dart_module_compiler else "",
        assets_tool_path = sdk.assets_tool.snapshot.path if sdk.assets_tool and sdk.assets_tool.snapshot else "",
        kernel_link_path = ctx.executable._kernel_link.path,
        merge_plists_path = ctx.executable._merge_plists.path,
        exec_tool_path = ctx.file.tool.path if ctx.file.tool else "",
        kmods = sorted([f.path for f in kmods]),
        deps_entries = deps_entries,
        module_entries = module_entries,
        pub_packages_entries = pub_entries,
    )]

_probe = rule(
    implementation = _probe_impl,
    attrs = {
        "deps": attr.label_list(cfg = app_deps_transition, aspects = [_pkg_probe_aspect]),
        "module_deps": attr.label_list(
            cfg = app_modules_transition,
            aspects = [flutter_kernel_module_aspect, _pkg_probe_aspect],
        ),
        "pub_packages": attr.label(
            cfg = "exec",
            providers = [DartInfo],
            aspects = [_pkg_probe_aspect],
        ),
        "defines": attr.string_list(),
        "flavor": attr.string(),
        "dart_defines": attr.label(cfg = app_modules_transition, providers = [DartDefinesInfo]),
        "tool": attr.label(cfg = "exec", allow_single_file = True),
        "_kernel_link": attr.label(
            default = Label("@rules_dart//dart/private/tools:kernel_link"),
            executable = True,
            cfg = "exec",
        ),
        "_merge_plists": attr.label(
            default = Label("//flutter/private/tools:merge_plists"),
            executable = True,
            cfg = "exec",
        ),
    },
    toolchains = ["@rules_flutter//flutter:toolchain_type"],
)

_APPLE_OUTPUTS = [
    "//command_line_option:cpu",
    "//command_line_option:apple_platform_type",
    "//command_line_option:apple_split_cpu",
    "//command_line_option:ios_minimum_os",
    "//command_line_option:macos_minimum_os",
    "//command_line_option:minimum_os_version",
]

def _platform_and_model_impl(settings, attr):
    out = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:platforms": [attr.platform],
        _PLUGINS_FROM_MODEL: attr.plugins_from_model,
    }
    if attr.platform_type:
        ios = attr.platform_type == "ios"
        out.update({
            "//command_line_option:cpu": attr.cpu,
            "//command_line_option:apple_platform_type": attr.platform_type,
            "//command_line_option:apple_split_cpu": attr.split_cpu,
            "//command_line_option:ios_minimum_os": attr.min_os if ios else None,
            "//command_line_option:macos_minimum_os": None if ios else attr.min_os,
            "//command_line_option:minimum_os_version": attr.min_os,
        })
    else:
        for key in _APPLE_OUTPUTS:
            out[key] = settings[key]
    return out

_platform_and_model = transition(
    implementation = _platform_and_model_impl,
    inputs = _APPLE_OUTPUTS,
    outputs = [
        "//command_line_option:compilation_mode",
        "//command_line_option:platforms",
        _PLUGINS_FROM_MODEL,
    ] + _APPLE_OUTPUTS,
)

def _wrapped_impl(ctx):
    return [ctx.attr.probe[0][_ProbeInfo]]

_wrapped = rule(
    implementation = _wrapped_impl,
    attrs = {
        "probe": attr.label(cfg = _platform_and_model, providers = [_ProbeInfo]),
        "platform": attr.label(mandatory = True),
        "platform_type": attr.string(),
        "cpu": attr.string(),
        "split_cpu": attr.string(),
        "min_os": attr.string(),
        "plugins_from_model": attr.bool(mandatory = True),
    },
)

_CompareInfo = provider(doc = "Probe builds keyed by target name.", fields = ["builds"])

def _compare_impl(ctx):
    return [_CompareInfo(builds = {b.label.name: b[_ProbeInfo] for b in ctx.attr.builds})]

_compare = rule(
    implementation = _compare_impl,
    attrs = {"builds": attr.label_list(providers = [_ProbeInfo])},
)

def _fake_apple_plugin_lib_impl(ctx):
    cc_info = CcInfo(compilation_context = cc_common.create_compilation_context())
    return [
        DefaultInfo(),
        cc_info,
        FlutterApplePluginInfo(
            module_name = ctx.label.name,
            platform = ctx.attr.platform,
            swift_srcs = depset(),
            objc_srcs = depset(),
            headers = depset(),
            modulemap = None,
            sdk_frameworks = [],
            sdk_dylibs = [],
        ),
    ]

_fake_apple_plugin_lib = rule(
    implementation = _fake_apple_plugin_lib_impl,
    attrs = {"platform": attr.string(mandatory = True)},
)

def _fake_linux_plugin_lib_impl(_ctx):
    return [
        DefaultInfo(),
        FlutterLinuxPluginInfo(
            srcs = depset(),
            hdrs = depset(),
            include_dirs = depset(),
        ),
    ]

_fake_linux_plugin_lib = rule(implementation = _fake_linux_plugin_lib_impl)

def _fake_windows_plugin_lib_impl(_ctx):
    return [
        DefaultInfo(),
        FlutterWindowsPluginInfo(
            srcs = depset(),
            hdrs = depset(),
            include_dirs = depset(),
        ),
    ]

_fake_windows_plugin_lib = rule(implementation = _fake_windows_plugin_lib_impl)

def _failing_plugin_lib_impl(ctx):
    fail(ctx.attr.message)

_failing_plugin_lib = rule(
    implementation = _failing_plugin_lib_impl,
    attrs = {"message": attr.string(mandatory = True)},
)

def _exec_and_model_test_impl(ctx):
    """Checks exec tools share one configuration while target & pub_packages select()s behave properly."""
    env = analysistest.begin(ctx)
    b = analysistest.target_under_test(env)[_CompareInfo].builds
    plugin_label = str(Label("//flutter/tests:_pfm_plugin"))
    pub_pkgs_label = str(Label("//flutter/tests:_pfm_pub_packages"))

    ios_plain = b["_pfm_ios_plain"]
    ios_model = b["_pfm_ios_model"]
    macos_plain = b["_pfm_macos_plain"]
    macos_model = b["_pfm_macos_model"]
    linux_plain = b["_pfm_linux_plain"]
    linux_model = b["_pfm_linux_model"]

    # Every exec tool must be built once across plain and plugins_from_model builds,
    # with no -ST- Starlark-transition configuration hash.
    for other_name, other in [
        ("ios_model", ios_model),
        ("macos_plain", macos_plain),
        ("macos_model", macos_model),
        ("linux_plain", linux_plain),
        ("linux_model", linux_model),
    ]:
        for field_name, plain_val, other_val in [
            ("module_compiler_path", ios_plain.module_compiler_path, other.module_compiler_path),
            ("assets_tool_path", ios_plain.assets_tool_path, other.assets_tool_path),
            ("kernel_link_path", ios_plain.kernel_link_path, other.kernel_link_path),
            ("merge_plists_path", ios_plain.merge_plists_path, other.merge_plists_path),
            ("exec_tool_path", ios_plain.exec_tool_path, other.exec_tool_path),
        ]:
            asserts.true(env, bool(plain_val), "%s must be non-empty" % field_name)
            asserts.false(env, "-ST-" in other_val, "%s (%s) must use plain exec config: %s" % (other_name, field_name, other_val))
            asserts.equals(
                env,
                plain_val,
                other_val,
                "%s (%s) must share the exact same exec configuration as ios_plain" % (other_name, field_name),
            )

        # `flutter_pub_packages` itself stays in the plain exec configuration, shared across apps.
        asserts.equals(
            env,
            ios_plain.pub_packages_entries[pub_pkgs_label].bin_dir,
            other.pub_packages_entries[pub_pkgs_label].bin_dir,
            "%s: flutter_pub_packages must share one exec configuration" % other_name,
        )
        asserts.false(
            env,
            other.pub_packages_entries[pub_pkgs_label].plugins_from_model,
            "%s: flutter_pub_packages itself must see plugins_from_model=False" % other_name,
        )

    # `flutter_pub_packages.deps` (`_no_apple_libraries`) still sets plugins_from_model=True
    # and suppresses plugin native/Apple libraries in exec config, even when the app had False.
    for name, build in [
        ("ios_plain", ios_plain),
        ("ios_model", ios_model),
        ("linux_plain", linux_plain),
        ("linux_model", linux_model),
    ]:
        pub_dep = build.pub_packages_entries[plugin_label]
        asserts.true(env, pub_dep.plugins_from_model, "%s: pub_packages.deps must have plugins_from_model=True" % name)
        asserts.equals(env, (), pub_dep.apple_libs, "%s: pub_packages.deps must suppress apple_libs" % name)
        asserts.equals(env, (), pub_dep.privacy_files, "%s: pub_packages.deps must suppress privacy_files" % name)
        asserts.equals(env, (), pub_dep.linux_libs, "%s: pub_packages.deps must suppress plugins_from_model_on linux_libs" % name)
        asserts.equals(env, (), pub_dep.windows_libs, "%s: pub_packages.deps must suppress plugins_from_model_on windows_libs" % name)

    # App target `deps` keeps target-configuration `select()` behavior across iOS, macOS, and Linux.
    asserts.equals(env, ("_pfm_apple_ios_lib",), ios_plain.deps_entries[plugin_label].apple_libs)
    asserts.equals(env, ("_pfm_ios.xcprivacy",), ios_plain.deps_entries[plugin_label].privacy_files)
    asserts.equals(env, (), ios_model.deps_entries[plugin_label].apple_libs)
    asserts.equals(env, (), ios_model.deps_entries[plugin_label].privacy_files)

    asserts.equals(env, ("_pfm_apple_macos_lib",), macos_plain.deps_entries[plugin_label].apple_libs)
    asserts.equals(env, ("_pfm_macos.xcprivacy",), macos_plain.deps_entries[plugin_label].privacy_files)
    asserts.equals(env, (), macos_model.deps_entries[plugin_label].apple_libs)
    asserts.equals(env, (), macos_model.deps_entries[plugin_label].privacy_files)

    asserts.equals(env, ("_pfm_linux_lib",), linux_plain.deps_entries[plugin_label].linux_libs)
    asserts.equals(env, (), linux_model.deps_entries[plugin_label].linux_libs)

    return analysistest.end(env)

_exec_and_model_test = analysistest.make(_exec_and_model_test_impl)

def _real_app_exec_tools_test_impl(ctx):
    """Checks real `flutter_application` actions have no -ST- on tool inputs under plugins_from_model=True."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    tool_inputs = []
    for action in analysistest.target_actions(env):
        for f in action.inputs.to_list():
            if ("-exec/" in f.path or "-exec-" in f.path) and (
                f.basename.startswith("kernel_link") or
                f.basename.startswith("assets_tool") or
                f.basename.startswith("import_check") or
                f.basename.startswith("layering_check") or
                f.basename.startswith("merge_plists")
            ):
                tool_inputs.append(f.path)
                asserts.false(env, "-ST-" in f.path, "tool input %s must not carry Starlark transition hash" % f.path)
    asserts.true(env, len(tool_inputs) > 0, "expected exec tool inputs on %s" % tut.label)
    return analysistest.end(env)

_real_app_exec_tools_test = analysistest.make(
    _real_app_exec_tools_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        str(Label("//flutter/private/settings:plugins_from_model")): True,
    },
)

_real_plist_exec_tools_test = analysistest.make(
    _real_app_exec_tools_test_impl,
    config_settings = {
        str(Label("//flutter/private/settings:plugins_from_model")): True,
    },
)

def _real_model_wrapper_analyzes_test_impl(ctx):
    """Checks `flutter_ios_model_application` suppresses target apple_libs while keeping plugins."""
    env = analysistest.begin(ctx)
    app_info = analysistest.target_under_test(env)[FlutterApplicationInfo]
    asserts.equals(env, [], app_info.apple_plugin_libraries.to_list())
    asserts.equals(env, [], app_info.apple_privacy_manifests.to_list())
    return analysistest.end(env)

_real_model_wrapper_analyzes_test = analysistest.make(
    _real_model_wrapper_analyzes_test_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
    },
)

def _pub_packages_macos_exec_test_impl(ctx):
    """Checks `_no_apple_libraries` still suppresses macOS apple_libs on a macOS execution platform."""
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    plugin_label = str(Label("//flutter/tests:_pfm_plugin"))
    entries = {e.label: e for e in tut[_PkgProbeInfo].entries.to_list()}
    asserts.true(env, plugin_label in entries, "expected plugin in pub_packages.deps: %s" % entries.keys())
    plugin_entry = entries[plugin_label]
    asserts.true(env, plugin_entry.plugins_from_model, "pub_packages.deps must set plugins_from_model=True")
    asserts.equals(env, (), plugin_entry.apple_libs, "macOS exec host must not pull macOS apple_libs")
    asserts.equals(env, (), plugin_entry.privacy_files, "macOS exec host must not pull macOS privacy_files")
    return analysistest.end(env)

_pub_packages_macos_exec_test = analysistest.make(
    _pub_packages_macos_exec_test_impl,
    config_settings = {
        "//command_line_option:host_platform": str(Label("//flutter/platforms:macos_arm64")),
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
    },
)

def _pub_packages_host_probe_impl(ctx):
    return [ctx.attr.pub_packages[_PkgProbeInfo]]

_pub_packages_host_probe = rule(
    implementation = _pub_packages_host_probe_impl,
    attrs = {
        "pub_packages": attr.label(
            cfg = "exec",
            providers = [DartInfo],
            aspects = [_pkg_probe_aspect],
        ),
    },
)

def _ios_debug_macos_host_test_impl(ctx):
    """Checks iOS `-c dbg` on a macOS host keeps iOS apple_libs while suppressing unbuildable macOS in module_deps."""
    env = analysistest.begin(ctx)
    probe = analysistest.target_under_test(env)[_ProbeInfo]
    plugin_label = str(Label("//flutter/tests:_pfm_unbuildable_macos_plugin"))
    asserts.equals(env, ctx.attr.expected_deps_model, probe.deps_entries[plugin_label].plugins_from_model)
    asserts.equals(env, ("_pfm_apple_ios_lib",), probe.deps_entries[plugin_label].apple_libs)
    asserts.true(env, probe.module_entries[plugin_label].plugins_from_model, "debug module_deps must force plugins_from_model=True")
    asserts.equals(env, (), probe.module_entries[plugin_label].apple_libs)
    return analysistest.end(env)

_ios_debug_macos_host_test = analysistest.make(
    _ios_debug_macos_host_test_impl,
    attrs = {"expected_deps_model": attr.bool(mandatory = True)},
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:host_platform": str(Label("//flutter/platforms:macos_arm64")),
        "//command_line_option:platforms": str(Label("@apple_support//platforms:ios_arm64")),
        _PLUGINS_FROM_MODEL: False,
    },
)

_ios_mixed_model_macos_host_test = analysistest.make(
    _ios_debug_macos_host_test_impl,
    attrs = {"expected_deps_model": attr.bool(mandatory = True)},
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:host_platform": str(Label("//flutter/platforms:macos_arm64")),
        "//command_line_option:platforms": str(Label("@apple_support//platforms:ios_arm64")),
        _PLUGINS_FROM_MODEL: True,
    },
)

def _real_macos_unbuildable_fails_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "unbuildable on macOS")
    return analysistest.end(env)

_real_macos_unbuildable_fails_test = analysistest.make(
    _real_macos_unbuildable_fails_test_impl,
    expect_failure = True,
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
        _PLUGINS_FROM_MODEL: False,
    },
)

def plugins_from_model_config_test_suite(name):
    """Registers `plugins_from_model` scoping and exec-sharing tests.

    Args:
      name: The test suite name.
    """
    _fake_apple_plugin_lib(name = "_pfm_apple_ios_lib", platform = "ios", tags = ["manual"])
    _fake_apple_plugin_lib(name = "_pfm_apple_macos_lib", platform = "macos", tags = ["manual"])
    _fake_linux_plugin_lib(name = "_pfm_linux_lib", tags = ["manual"])
    _fake_windows_plugin_lib(name = "_pfm_windows_lib", tags = ["manual"])
    write_file(name = "_pfm_ios_privacy", out = "_pfm_ios.xcprivacy", content = ["<plist/>"], tags = ["manual"])
    write_file(name = "_pfm_macos_privacy", out = "_pfm_macos.xcprivacy", content = ["<plist/>"], tags = ["manual"])
    write_file(name = "_pfm_exec_tool", out = "_pfm_exec_tool.txt", content = ["tool"], tags = ["manual"])
    write_file(name = "_pfm_base_plist", out = "_pfm_base.plist", content = ["<plist><dict/></plist>"], tags = ["manual"])
    write_file(name = "_pfm_plugin_dart", out = "_pfm_plugin.dart", content = ["int pfmPluginValue() => 1;"], tags = ["manual"])

    flutter_plugin(
        name = "_pfm_plugin",
        package_name = "pfm_plugin",
        srcs = [":_pfm_plugin_dart"],
        apple_libs = select({
            "@platforms//os:macos": [":_pfm_apple_macos_lib"],
            "@platforms//os:ios": [":_pfm_apple_ios_lib"],
            "//flutter/private/settings:plugins_from_model_on": [],
            "//conditions:default": [],
        }),
        apple_privacy_files = select({
            "@platforms//os:macos": [":_pfm_macos_privacy"],
            "@platforms//os:ios": [":_pfm_ios_privacy"],
            "//flutter/private/settings:plugins_from_model_on": [],
            "//conditions:default": [],
        }),
        linux_libs = select({
            "//flutter/private/settings:plugins_from_model_on": [],
            "//conditions:default": [":_pfm_linux_lib"],
        }),
        windows_libs = select({
            "//flutter/private/settings:plugins_from_model_on": [],
            "//conditions:default": [":_pfm_windows_lib"],
        }),
        platforms = ["ios", "macos", "linux", "windows"],
        tags = ["manual"],
    )

    flutter_pub_packages(
        name = "_pfm_pub_packages",
        deps = [":_pfm_plugin"],
        tags = ["manual"],
    )

    _probe(
        name = "_pfm_probe",
        deps = [":_pfm_plugin"],
        module_deps = [":_pfm_plugin"],
        pub_packages = ":_pfm_pub_packages",
        tool = ":_pfm_exec_tool",
        tags = ["manual"],
    )

    variants = [
        ("_pfm_ios_plain", "//flutter/platforms:ios_arm64", "ios", "ios_arm64", "arm64", "15.0", False),
        ("_pfm_ios_model", "//flutter/platforms:ios_arm64", "ios", "ios_arm64", "arm64", "15.0", True),
        ("_pfm_macos_plain", "//flutter/platforms:macos_arm64", "macos", "darwin_arm64", "arm64", "12.0", False),
        ("_pfm_macos_model", "//flutter/platforms:macos_arm64", "macos", "darwin_arm64", "arm64", "12.0", True),
        ("_pfm_linux_plain", "//flutter/platforms:linux_x64", "", "", "", "", False),
        ("_pfm_linux_model", "//flutter/platforms:linux_x64", "", "", "", "", True),
    ]
    builds = []
    for target_name, platform, platform_type, cpu, split_cpu, min_os, model in variants:
        _wrapped(
            name = target_name,
            probe = ":_pfm_probe",
            platform = platform,
            platform_type = platform_type,
            cpu = cpu,
            split_cpu = split_cpu,
            min_os = min_os,
            plugins_from_model = model,
            tags = ["manual"],
        )
        builds.append(":" + target_name)

    _compare(name = "_pfm_compare", builds = builds, tags = ["manual"])
    _exec_and_model_test(name = name + "_exec_and_model", target_under_test = ":_pfm_compare", size = "small")

    flutter_application(
        name = "_pfm_real_app",
        package_name = "pfm_real_app",
        main = "lib/language_version_main.dart",
        pub_packages = ":_pfm_pub_packages",
        deps = ["//flutter/tests/defines_config_fixture:plugin"],
        tags = ["manual"],
    )
    flutter_ios_model_application(
        name = "_pfm_real_model_app",
        application = ":_pfm_real_app",
        model = "apple_model.json",
        tags = ["manual"],
    )
    _real_app_exec_tools_test(
        name = name + "_real_app_exec_tools",
        target_under_test = ":_pfm_real_app",
        size = "small",
    )
    _real_model_wrapper_analyzes_test(
        name = name + "_real_model_wrapper",
        target_under_test = ":_pfm_real_model_app",
        size = "small",
    )

    flutter_plist_merge(
        name = "_pfm_plist_merge",
        base = ":_pfm_base_plist",
        mode = "strict-add",
        output_basename = "Info.plist",
        tags = ["manual"],
    )
    _real_plist_exec_tools_test(
        name = name + "_real_plist_exec_tools",
        target_under_test = ":_pfm_plist_merge",
        size = "small",
    )

    _pub_packages_host_probe(
        name = "_pfm_pub_packages_host_probe",
        pub_packages = ":_pfm_pub_packages",
        tags = ["manual"],
    )
    _pub_packages_macos_exec_test(
        name = name + "_pub_packages_macos_exec",
        target_under_test = ":_pfm_pub_packages_host_probe",
        size = "small",
    )

    _failing_plugin_lib(
        name = "_pfm_unbuildable_macos",
        message = "unbuildable on macOS",
        tags = ["manual"],
    )
    flutter_plugin(
        name = "_pfm_unbuildable_macos_plugin",
        package_name = "pfm_unbuildable_macos_plugin",
        srcs = [":_pfm_plugin_dart"],
        apple_libs = select({
            "@platforms//os:macos": [":_pfm_unbuildable_macos"],
            "@platforms//os:ios": [":_pfm_apple_ios_lib"],
            "//flutter/private/settings:plugins_from_model_ios_on": [":_pfm_apple_ios_lib"],
            "//flutter/private/settings:plugins_from_model_on": [],
            "//conditions:default": [],
        }),
        platforms = ["ios", "macos"],
        tags = ["manual"],
    )
    _probe(
        name = "_pfm_unbuildable_probe",
        deps = [":_pfm_unbuildable_macos_plugin"],
        module_deps = [":_pfm_unbuildable_macos_plugin"],
        pub_packages = ":_pfm_pub_packages",
        tool = ":_pfm_exec_tool",
        tags = ["manual"],
    )
    _ios_debug_macos_host_test(
        name = name + "_ios_debug_macos_host",
        target_under_test = ":_pfm_unbuildable_probe",
        expected_deps_model = False,
        size = "small",
    )
    _ios_mixed_model_macos_host_test(
        name = name + "_ios_mixed_model_macos_host",
        target_under_test = ":_pfm_unbuildable_probe",
        expected_deps_model = True,
        size = "small",
    )
    _real_macos_unbuildable_fails_test(
        name = name + "_real_macos_unbuildable_fails",
        target_under_test = ":_pfm_unbuildable_macos_plugin",
        size = "small",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_exec_and_model",
            ":" + name + "_real_app_exec_tools",
            ":" + name + "_real_model_wrapper",
            ":" + name + "_real_plist_exec_tools",
            ":" + name + "_pub_packages_macos_exec",
            ":" + name + "_ios_debug_macos_host",
            ":" + name + "_ios_mixed_model_macos_host",
            ":" + name + "_real_macos_unbuildable_fails",
        ],
    )
