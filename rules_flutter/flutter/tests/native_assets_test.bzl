"""Analysis tests for the code and data assets of Flutter targets.

A package's build hook runs through rules_dart's hook runner from a
`flutter_library` or `flutter_plugin` as from a `dart_library`, and an
application or test turns its closure's hook outputs and `dart_code_asset`s
into the native-assets manifest and one bundle directory (`code_assets.bzl`).
These tests state what each rule registers for that, and the analysis-time
failures a wrong declaration gets.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@rules_cc//cc/common:cc_shared_library_info.bzl", "CcSharedLibraryInfo")
load("@rules_dart//dart:providers.bzl", "DartInfo", "DartPackageInfo")
load("//flutter:defs.bzl", "flutter_application")
load("//flutter:native_assets.bzl", "flutter_data_asset")
load("//flutter/private:code_assets.bzl", "native_asset_framework_name", "runfiles_relative")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:flutter_ios_application.bzl", "flutter_ios_native_frameworks")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _legacy_dart_library_impl(ctx):
    # The minimal record shape, matching rules_dart's own
    # `//dart/tests/no_lv_fixture`: `package_name` and `lib_root` and nothing
    # else. Built by hand on purpose — a fixture asserting that older producers
    # still work cannot be written through a constructor that makes them
    # current.
    pkg = DartPackageInfo(
        package_name = ctx.attr.package_name,
        lib_root = ctx.label.package,
    )
    return [
        DefaultInfo(files = depset(ctx.files.srcs)),
        DartInfo(
            package_name = ctx.attr.package_name,
            lib_root = ctx.label.package,
            transitive_srcs = depset(ctx.files.srcs),
            transitive_resources = depset(),
            transitive_packages = depset([pkg]),
        ),
    ]

legacy_dart_library = rule(
    implementation = _legacy_dart_library_impl,
    attrs = {
        "package_name": attr.string(mandatory = True),
        "srcs": attr.label_list(allow_files = [".dart"]),
    },
    doc = "Emits a `DartPackageInfo` with only `package_name` and `lib_root`, as a producer predating its optional fields does.",
)

def _framework_name_impl(ctx):
    env = unittest.begin(ctx)

    # Strips the `.dylib` extension; sanitizes nothing it doesn't need to.
    asserts.equals(env, "objective_c", native_asset_framework_name("objective_c.dylib"))

    # Strips a leading `lib` only when it's a dylib (matches frameworkUri).
    asserts.equals(env, "sqlite3", native_asset_framework_name("libsqlite3.dylib"))

    # Sanitizes characters outside [A-Za-z0-9_-].
    asserts.equals(env, "my-lib_2", native_asset_framework_name("my-lib_2.dylib"))
    asserts.equals(env, "foobar", native_asset_framework_name("foo.bar.dylib"))

    # A `lib` prefix is kept when there is no `.dylib` extension to strip.
    asserts.equals(env, "libfoo", native_asset_framework_name("libfoo"))
    return unittest.end(env)

_framework_name_test = unittest.make(_framework_name_impl)

def _runfiles_relative_impl(ctx):
    env = unittest.begin(ctx)

    # A test's libraries, seen from the project directory it runs in.
    asserts.equals(env, "t.native_assets/", runfiles_relative("_main/app", "_main/app/t.native_assets"))
    asserts.equals(env, "app/t.native_assets/", runfiles_relative("_main", "_main/app/t.native_assets"))
    asserts.equals(env, "../b/t.native_assets/", runfiles_relative("_main/a", "_main/b/t.native_assets"))

    # Another repository's, from the main one, and the other way round.
    asserts.equals(env, "../repo/pkg/t.native_assets/", runfiles_relative("_main", "repo/pkg/t.native_assets"))
    asserts.equals(env, "../../_main/t.native_assets/", runfiles_relative("_main/../repo/pkg", "_main/t.native_assets"))
    asserts.equals(env, "", runfiles_relative("_main/a/", "_main/a"))
    return unittest.end(env)

_runfiles_relative_test = unittest.make(_runfiles_relative_impl)

def _actions(env, mnemonic):
    return [a for a in analysistest.target_actions(env) if a.mnemonic == mnemonic]

def _flag_value(argv, flag):
    for i, arg in enumerate(argv):
        if arg == flag and i + 1 < len(argv):
            return argv[i + 1]
    return None

def _hook_library_impl(ctx):
    """A `flutter_library` with a build hook compiles it once and runs it once."""
    env = analysistest.begin(ctx)
    compiles = _actions(env, "DartHookCompile")
    asserts.equals(env, 1, len(compiles), "one DartHookCompile")
    compile_outputs = sorted([f.basename for f in compiles[0].outputs.to_list()])
    asserts.equals(
        env,
        ["hook_library.hook_build.dill", "hook_library.hook_build.dill.unused_inputs"],
        compile_outputs,
        "hook compile outputs",
    )
    asserts.true(env, "--unused-inputs-list" in compiles[0].argv, "DartHookCompile passes --unused-inputs-list")
    runs = _actions(env, "DartBuildHook")
    asserts.equals(env, 1, len(runs), "one DartBuildHook")
    for action in runs:
        asserts.true(env, "build" in action.argv, "the runner's build command: %s" % action.argv)
        outputs = sorted([f.basename for f in action.outputs.to_list()])
        asserts.equals(
            env,
            ["hook_library.hook", "hook_library.hook.unused_inputs"],
            outputs,
            "the hook output directory and unused inputs list",
        )
        asserts.true(env, "--unused-inputs-list" in action.argv, "DartBuildHook passes --unused-inputs-list")
        build_inputs = [action.argv[i + 1] for i, a in enumerate(action.argv) if a == "--input"]
        asserts.equals(
            env,
            ["flutter/tests/dart_asset_fixture/hook_library/lib/hook_fixture.dart"],
            build_inputs,
            "DartBuildHook --input names only the package's own Dart sources",
        )
    return analysistest.end(env)

# Pinned to Linux: an iOS device runs under `_ios_device_hook_library_test`,
# and a macOS host target uses Xcode's toolchain (`_macos_hook_library_test`).
_LINUX_CONFIG = {"//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64"))}

_hook_library_test = analysistest.make(_hook_library_impl, config_settings = _LINUX_CONFIG)

# On a macOS host the hook compiles and runs for macOS, with Xcode's toolchain.
_macos_hook_library_test = analysistest.make(
    _hook_library_impl,
    config_settings = {"//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64"))},
)

def _ios_device_hook_library_impl(ctx):
    """For an iOS device the hook compiles and runs for the iphoneos SDK on arm64."""
    env = analysistest.begin(ctx)
    asserts.equals(env, 1, len(_actions(env, "DartHookCompile")), "one DartHookCompile for an iOS device")
    runs = _actions(env, "DartBuildHook")
    asserts.equals(env, 1, len(runs), "one DartBuildHook")
    argv = runs[0].argv if runs else []
    asserts.equals(env, "ios", _flag_value(argv, "--target-os"), "--target-os in %s" % argv)
    asserts.equals(env, "iphoneos", _flag_value(argv, "--ios-sdk"), "--ios-sdk in %s" % argv)
    asserts.equals(env, "arm64", _flag_value(argv, "--target-arch"), "--target-arch in %s" % argv)
    return analysistest.end(env)

def _ios_simulator_hook_library_impl(ctx):
    """For an iOS simulator the hook compiles and runs for the simulator SDK, on arm64 too."""
    env = analysistest.begin(ctx)
    asserts.equals(env, 1, len(_actions(env, "DartHookCompile")), "one DartHookCompile")
    runs = _actions(env, "DartBuildHook")
    asserts.equals(env, 1, len(runs), "one DartBuildHook")
    argv = runs[0].argv if runs else []
    asserts.equals(env, "iphonesimulator", _flag_value(argv, "--ios-sdk"), "--ios-sdk in %s" % argv)
    asserts.equals(env, "arm64", _flag_value(argv, "--target-arch"), "--target-arch in %s" % argv)
    return analysistest.end(env)

# An arm64 simulator: the SDK comes from the C toolchain, not the CPU, so a
# Mac with Xcode's toolchain only.
_ios_simulator_hook_library_test = analysistest.make(
    _ios_simulator_hook_library_impl,
    config_settings = {"//command_line_option:platforms": str(Label("//flutter/private:ios_sim_arm64"))},
)

def _ios_hook_frameworks_impl(ctx):
    """The hook libraries of an iOS simulator app become one tree of frameworks.

    Unless the target says the app embeds that tree, a validation fails the
    build when a hook built a library, so a hand-written `ios_application`
    cannot build without them and fail only when it loads one.
    """
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    wraps = _actions(env, "FlutterIOSHookFrameworks")
    asserts.equals(env, 1, len(wraps), "one FlutterIOSHookFrameworks")
    trees = target[OutputGroupInfo].hook_frameworks.to_list()
    asserts.equals(env, ["Frameworks"], [f.basename for f in trees], "the hook_frameworks output group")
    checks = _actions(env, "FlutterIOSHookFrameworksCheck")

    # The aspects' own checks (imports) are validations too; only the stamp
    # is this rule's.
    stamps = [
        f
        for f in getattr(target[OutputGroupInfo], "_validation").to_list()
        if f.basename == "check.stamp"
    ]
    if ctx.attr.embedded:
        asserts.equals(env, 0, len(checks), "no check when the app embeds the tree")
        asserts.equals(env, [], stamps, "no validation when the app embeds the tree")
    else:
        asserts.equals(env, 1, len(checks), "one FlutterIOSHookFrameworksCheck")
        argv = checks[0].argv if checks else []
        asserts.equals(env, str(target.label), _flag_value(argv, "--label"), "--label in %s" % argv)
        asserts.true(env, _flag_value(argv, "--code-assets-dir") != None, "--code-assets-dir in %s" % argv)
        asserts.equals(env, 1, len(stamps), "the check is a validation")
    return analysistest.end(env)

_ios_hook_frameworks_test = analysistest.make(
    _ios_hook_frameworks_impl,
    attrs = {"embedded": attr.bool(mandatory = True)},
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:platforms": str(Label("//flutter/private:ios_sim_arm64")),
    },
)

_ios_device_hook_library_test = analysistest.make(
    _ios_device_hook_library_impl,
    config_settings = {
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:ios_multi_cpus": ["arm64"],
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
    },
)

def _manifest_impl(ctx):
    """An app or test writes one manifest over the closure's hook outputs and code assets."""
    env = analysistest.begin(ctx)
    manifests = _actions(env, "DartNativeAssets")
    asserts.equals(env, 1, len(manifests), "one DartNativeAssets")
    for action in manifests:
        argv = action.argv
        asserts.equals(env, ctx.attr.style, _flag_value(argv, "--style"), "--style in %s" % argv)
        assets = [argv[i + 1] for i, a in enumerate(argv) if a == "--assets"]
        basenames = sorted([a.split("/")[-1] for a in assets])
        asserts.equals(env, ["code_asset.assets.json", "hook_library.hook"], basenames, "--assets in %s" % argv)
        if ctx.attr.runfiles_prefix:
            asserts.equals(env, ctx.attr.runfiles_prefix, _flag_value(argv, "--runfiles-prefix"), "--runfiles-prefix in %s" % argv)
        bundles = [f for f in action.outputs.to_list() if f.is_directory]
        asserts.equals(env, 1, len(bundles), "the bundle directory is an output")
    return analysistest.end(env)

_MANIFEST_ATTRS = {
    "style": attr.string(mandatory = True),
    "runfiles_prefix": attr.string(),
}

_manifest_test = analysistest.make(_manifest_impl, attrs = _MANIFEST_ATTRS)

# Pinned to Linux: the bundle directory is the Android, Linux and macOS layout,
# and an iOS application puts each library in a framework instead. Debug,
# because an AOT build for Linux is analysable only on a Linux host.
_LINUX_DEBUG_CONFIG = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
}

_linux_manifest_test = analysistest.make(
    _manifest_impl,
    attrs = _MANIFEST_ATTRS,
    config_settings = _LINUX_DEBUG_CONFIG,
)

# A macOS app takes the bundle directory too, and `flutter_macos_native_libs`
# copies its files into `Contents/Frameworks`, where the loader finds each by
# its file name. Its hook runs with Xcode's toolchain, so a Mac only.
_macos_manifest_test = analysistest.make(
    _manifest_impl,
    attrs = _MANIFEST_ATTRS,
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
    },
)

def _expect_failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.expected_substring)
    return analysistest.end(env)

_expect_failure_test = analysistest.make(
    _expect_failure_test_impl,
    expect_failure = True,
    attrs = {
        "expected_substring": attr.string(mandatory = True),
    },
)

_NON_WINDOWS = select({
    "@platforms//os:windows": ["@platforms//:incompatible"],
    "//conditions:default": [],
})

def _stub_shared_library_impl(ctx):
    out = ctx.actions.declare_file("lib" + ctx.label.name + ".so")
    ctx.actions.write(out, "stub")
    return [
        DefaultInfo(files = depset([out])),
        CcSharedLibraryInfo(
            dynamic_deps = depset(),
            exports = [],
            link_once_static_libs = depset(),
            linker_input = struct(
                libraries = [struct(dynamic_library = out)],
            ),
        ),
    ]

stub_shared_library = rule(
    implementation = _stub_shared_library_impl,
    doc = "Minimal CcSharedLibraryInfo provider requiring no C/C++ toolchain to analyze.",
)

def _mock_cc_toolchain_impl(ctx):
    return [platform_common.ToolchainInfo(
        cc = struct(_toolchain_label = ctx.attr.toolchain_label),
    )]

_mock_cc_toolchain = rule(
    implementation = _mock_cc_toolchain_impl,
    attrs = {
        "toolchain_label": attr.string(mandatory = True),
    },
    doc = "Minimal C/C++ toolchain provider exposing `_toolchain_label` for analysis tests.",
)

_AndroidAssetGraphActionsInfo = provider(
    doc = "Collects actions across a Flutter application's `deps`, `module_deps`, and `code_assets` edges.",
    fields = {
        "actions": "depset[Action]: Transitive actions across the application's Dart/asset graph.",
    },
)

def _android_asset_graph_actions_aspect_impl(target, ctx):
    transitive = []
    for attr_name in ("deps", "module_deps", "code_assets"):
        for dep in getattr(ctx.rule.attr, attr_name, []):
            if _AndroidAssetGraphActionsInfo in dep:
                transitive.append(dep[_AndroidAssetGraphActionsInfo].actions)
    return [_AndroidAssetGraphActionsInfo(
        actions = depset(target.actions, transitive = transitive),
    )]

_android_asset_graph_actions_aspect = aspect(
    implementation = _android_asset_graph_actions_aspect_impl,
    attr_aspects = ["deps", "module_deps", "code_assets"],
    doc = "Collects actions across `deps`, `module_deps`, and `code_assets`.",
)

def _android_debug_host_local_config_cc_impl(ctx):
    """A debug Android app analyzes cleanly even when the host C/C++ toolchain is `local_config_cc`."""
    env = analysistest.begin(ctx)
    asserts.equals(env, 1, len(_actions(env, "DartKernelLink")), "debug Android app links modular kernels")
    manifests = _actions(env, "DartNativeAssets")
    asserts.equals(env, 1, len(manifests), "one DartNativeAssets")
    if manifests:
        input_basenames = [f.basename for f in manifests[0].inputs.to_list()]
        asserts.true(
            env,
            "libandroid_debug_stub_shared.so" in input_basenames,
            "DartNativeAssets on Android must bundle the Android shared library: %s" % input_basenames,
        )
        asserts.false(
            env,
            any([b.endswith(".unregistered_cc_toolchain") for b in input_basenames]),
            "DartNativeAssets on Android must not receive host deferred error output: %s" % input_basenames,
        )
    target = analysistest.target_under_test(env)
    graph_actions = target[_AndroidAssetGraphActionsInfo].actions.to_list()
    deferred_errors = [a for a in graph_actions if a.mnemonic == "DartCodeAssetToolchainError"]
    asserts.equals(
        env,
        1,
        len(deferred_errors),
        "module_deps host transition must defer local_config_cc error instead of failing analysis",
    )
    return analysistest.end(env)

_android_debug_host_local_config_cc_test = analysistest.make(
    _android_debug_host_local_config_cc_impl,
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:extra_toolchains": [
            str(Label("//flutter/tests:_mock_host_local_config_cc_toolchain")),
            str(Label("//flutter/tests:_mock_android_ndk_cc_toolchain")),
        ],
        "//command_line_option:platforms": str(Label("//flutter/platforms:android_arm64")),
        str(Label("//flutter:profile")): False,
    },
    extra_target_under_test_aspects = [_android_asset_graph_actions_aspect],
)

def native_assets_test_suite(name):
    """Defines the analysis tests and pure-function tests for Flutter assets.

    Args:
      name: The test_suite target name.
    """
    flutter_data_asset(
        name = "_data_bad_id",
        asset_id = "not-a-package-id",
        file = "BUILD.bazel",
        tags = ["manual"],
    )
    _expect_failure_test(
        name = name + "_data_asset_id_format",
        target_under_test = ":_data_bad_id",
        expected_substring = "must start with `package:`",
    )

    # Ownership is checked where the asset is declared, not where it is
    # reached — so a `flutter_library` naming an id namespaced to some other
    # package fails on its own analysis, with no application involved.
    _expect_failure_test(
        name = name + "_misowned_code_asset",
        target_under_test = "//flutter/tests/dart_asset_fixture:misowned_asset_fixture",
        expected_substring = "is not namespaced to this package",
        target_compatible_with = HOST_COMPATIBLE,
    )

    _hook_library_test(
        name = name + "_hook_library",
        target_under_test = "//flutter/tests/dart_asset_fixture/hook_library",
        target_compatible_with = HOST_COMPATIBLE,
    )

    _macos_hook_library_test(
        name = name + "_macos_hook_library",
        target_under_test = "//flutter/tests/dart_asset_fixture/hook_library",
        target_compatible_with = ["@platforms//os:macos"],
    )

    # Build hooks run for the iOS simulator, not yet for a device.
    _ios_simulator_hook_library_test(
        name = name + "_ios_simulator_hook_library",
        target_under_test = "//flutter/tests/dart_asset_fixture/hook_library",
        target_compatible_with = ["@platforms//os:macos"],
    )

    # A hand-written `ios_application` (the default) and `flutter_ios_app`
    # (which copies the hook_frameworks tree to the app root).
    for embedded in (False, True):
        suffix = "embedded" if embedded else "not_embedded"
        flutter_ios_native_frameworks(
            name = name + "_ios_native_frameworks_" + suffix,
            application = "//flutter/tests/dart_asset_fixture/app:ios_hook_app",
            hook_frameworks_embedded = embedded,
            tags = ["manual"],
        )
        _ios_hook_frameworks_test(
            name = name + "_ios_hook_frameworks_" + suffix,
            target_under_test = ":" + name + "_ios_native_frameworks_" + suffix,
            embedded = embedded,
            target_compatible_with = ["@platforms//os:macos"],
        )

    _ios_device_hook_library_test(
        name = name + "_ios_device_hook_library",
        target_under_test = "//flutter/tests/dart_asset_fixture/hook_library",
        target_compatible_with = HOST_COMPATIBLE,
    )

    # An application's bundle slot holds the libraries, so the manifest names
    # each by its file name, as flutter_tools does on Android and Linux.
    _linux_manifest_test(
        name = name + "_app_manifest",
        target_under_test = "//flutter/tests/dart_asset_fixture/app:assets_app",
        style = "basename",
        target_compatible_with = HOST_COMPATIBLE,
    )

    _macos_manifest_test(
        name = name + "_macos_app_manifest",
        target_under_test = "//flutter/tests/dart_asset_fixture/app:assets_app",
        style = "basename",
        target_compatible_with = ["@platforms//os:macos"],
    )

    # A test runs out of runfiles, in its project's directory (its package's,
    # without a `pubspec`), so the manifest names each library by its path in
    # runfiles relative to that directory.
    _manifest_test(
        name = name + "_test_manifest",
        target_under_test = "//flutter/tests/dart_asset_fixture/app:assets_test",
        style = "runfiles",
        runfiles_prefix = "assets_test.native_assets/",
        target_compatible_with = HOST_COMPATIBLE,
    )

    small_unittest_suite(
        name + "_pure",
        _framework_name_test,
        _runfiles_relative_test,
    )

    _mock_cc_toolchain(
        name = "_mock_android_ndk_cc_impl",
        tags = ["manual"],
        toolchain_label = "@@androidndk//:cc-compiler-aarch64",
    )

    native.toolchain(
        name = "_mock_android_ndk_cc_toolchain",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:android"],
        toolchain = ":_mock_android_ndk_cc_impl",
        toolchain_type = "@bazel_tools//tools/cpp:toolchain_type",
    )

    _mock_cc_toolchain(
        name = "_mock_host_local_config_cc_impl",
        tags = ["manual"],
        toolchain_label = "@@rules_cc++cc_configure_extension+local_config_cc//:cc-compiler-host",
    )

    native.toolchain(
        name = "_mock_host_local_config_cc_toolchain",
        tags = ["manual"],
        toolchain = ":_mock_host_local_config_cc_impl",
        toolchain_type = "@bazel_tools//tools/cpp:toolchain_type",
    )

    flutter_application(
        name = "_android_debug_code_asset_app",
        main = "lib/language_version_main.dart",
        package_name = "android_debug_code_asset_app",
        tags = ["manual"],
        deps = [
            "//flutter/tests/dart_asset_fixture:android_debug_asset_fixture",
            "//flutter/tests/registrant_twin_fixture/app",
        ],
    )

    _android_debug_host_local_config_cc_test(
        name = name + "_android_debug_host_local_config_cc",
        target_compatible_with = _NON_WINDOWS,
        target_under_test = ":_android_debug_code_asset_app",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_data_asset_id_format",
            ":" + name + "_misowned_code_asset",
            ":" + name + "_hook_library",
            ":" + name + "_macos_hook_library",
            ":" + name + "_ios_simulator_hook_library",
            ":" + name + "_ios_hook_frameworks_not_embedded",
            ":" + name + "_ios_hook_frameworks_embedded",
            ":" + name + "_ios_device_hook_library",
            ":" + name + "_app_manifest",
            ":" + name + "_macos_app_manifest",
            ":" + name + "_test_manifest",
            ":" + name + "_pure",
            ":" + name + "_android_debug_host_local_config_cc",
        ],
    )
