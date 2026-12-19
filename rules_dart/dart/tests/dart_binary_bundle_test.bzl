"""Analysis and action tests for `dart_binary_bundle`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//dart:defs.bzl", "dart_binary", "dart_binary_bundle", "dart_code_asset")

visibility(["//dart/..."])

def _actions_with(env, mnemonic):
    return [a for a in analysistest.target_actions(env) if a.mnemonic == mnemonic]

def _plain_exe_bundle_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, 0, len(_actions_with(env, "DartCompile")))
    asserts.equals(env, 0, len(_actions_with(env, "DartNativeAssets")))
    bundles = _actions_with(env, "DartBinaryBundle")
    asserts.equals(env, 1, len(bundles))
    argv = bundles[0].argv
    asserts.true(env, "dartaotruntime" in argv[0].split("/")[-1], "DartBinaryBundle must run under dartaotruntime, got %s" % argv[0])
    asserts.true(env, argv[1].endswith("copy_tree.aot"), "DartBinaryBundle must run copy_tree.aot, got %s" % argv[1])
    asserts.false(env, "--runtime" in argv, "exe bundle should not pass --runtime")
    inputs = [f.basename for f in bundles[0].inputs.to_list()]
    asserts.false(env, "bundle_data.txt" in inputs, "include_data = False must omit data files")
    return analysistest.end(env)

_plain_exe_bundle_test = analysistest.make(_plain_exe_bundle_test_impl)

def _aot_plain_bundle_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, 0, len(_actions_with(env, "DartCompile")))
    asserts.equals(env, 0, len(_actions_with(env, "DartNativeAssets")))
    bundles = _actions_with(env, "DartBinaryBundle")
    asserts.equals(env, 1, len(bundles))
    argv = bundles[0].argv
    asserts.true(env, "dartaotruntime" in argv[0].split("/")[-1], "DartBinaryBundle must run under dartaotruntime, got %s" % argv[0])
    asserts.true(env, argv[1].endswith("copy_tree.aot"), "DartBinaryBundle must run copy_tree.aot, got %s" % argv[1])
    asserts.true(env, "--runtime" in argv, "aot-snapshot bundle must pass --runtime")
    inputs = [f.basename for f in bundles[0].inputs.to_list()]
    asserts.true(env, "dartaotruntime" in inputs or "dartaotruntime.exe" in inputs, "aot-snapshot bundle must include dartaotruntime")
    return analysistest.end(env)

_aot_plain_bundle_test = analysistest.make(_aot_plain_bundle_test_impl)

def _asset_exe_bundle_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, 1, len(_actions_with(env, "DartNativeAssets")))
    asserts.equals(env, 1, len(_actions_with(env, "DartCompile")))
    bundles = _actions_with(env, "DartBinaryBundle")
    asserts.equals(env, 1, len(bundles))
    return analysistest.end(env)

_asset_exe_bundle_test = analysistest.make(_asset_exe_bundle_test_impl)

def _include_data_bundle_test_impl(ctx):
    env = analysistest.begin(ctx)
    bundles = _actions_with(env, "DartBinaryBundle")
    asserts.equals(env, 1, len(bundles))
    inputs = [f.basename for f in bundles[0].inputs.to_list()]
    asserts.true(env, "bundle_data.txt" in inputs, "include_data = True must include data files")
    return analysistest.end(env)

_include_data_bundle_test = analysistest.make(_include_data_bundle_test_impl)

def _refused_mode_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(
        env,
        'dart_binary_bundle needs compile_mode = "exe"; build with -c opt',
    )
    return analysistest.end(env)

_refused_mode_test = analysistest.make(_refused_mode_test_impl, expect_failure = True)
_refused_auto_fastbuild_test = analysistest.make(
    _refused_mode_test_impl,
    expect_failure = True,
    config_settings = {"//command_line_option:compilation_mode": "fastbuild"},
)
_auto_opt_succeeds_test = analysistest.make(
    _plain_exe_bundle_test_impl,
    config_settings = {"//command_line_option:compilation_mode": "opt"},
)

def _cross_arm64_bundle_test_impl(ctx):
    env = analysistest.begin(ctx)
    compiles = _actions_with(env, "DartCompile")
    asserts.equals(env, 1, len(compiles))
    argv = " ".join(compiles[0].argv)
    asserts.true(env, "--target-os linux" in argv, "expected --target-os linux in %s" % argv)
    asserts.true(env, "--target-arch arm64" in argv, "expected --target-arch arm64 in %s" % argv)

    bundles = _actions_with(env, "DartBinaryBundle")
    asserts.equals(env, 1, len(bundles))
    if ctx.attr.expect_runtime:
        runtime_paths = [
            f.path
            for f in bundles[0].inputs.to_list()
            if "arm64" in f.path and "dartaotruntime" in f.path
        ]
        asserts.true(
            env,
            bool(runtime_paths),
            "expected arm64 cross_dartaotruntime in %s" % [f.path for f in bundles[0].inputs.to_list()],
        )
    return analysistest.end(env)

_cross_arm64_bundle_test = analysistest.make(
    _cross_arm64_bundle_test_impl,
    attrs = {"expect_runtime": attr.bool(default = False)},
    config_settings = {"//command_line_option:platforms": str(Label("//dart/tests:bundle_linux_arm64"))},
)

def _platform_bundle_transition_impl(settings, attr):
    _ = settings
    return {"//command_line_option:platforms": str(attr.platform)}

_platform_bundle_transition = transition(
    implementation = _platform_bundle_transition_impl,
    inputs = [],
    outputs = ["//command_line_option:platforms"],
)

def _platform_bundle_impl(ctx):
    files = ctx.attr.target[0][DefaultInfo].files.to_list()
    return [
        DefaultInfo(
            files = depset(files),
            runfiles = ctx.runfiles(files = files),
        ),
    ]

platform_bundle = rule(
    implementation = _platform_bundle_impl,
    attrs = {
        "target": attr.label(
            mandatory = True,
            cfg = _platform_bundle_transition,
            doc = "The `dart_binary_bundle` to evaluate under `platform`.",
        ),
        "platform": attr.label(
            mandatory = True,
            doc = "Target platform constraint for `target`.",
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
    doc = "Exposes a `dart_binary_bundle` built for `platform` in runfiles.",
)

def dart_binary_bundle_test_suite(name):
    """Declares analysis tests for `dart_binary_bundle`.

    Args:
      name: Name of the generated `test_suite` target.
    """
    native.platform(
        name = "bundle_linux_arm64",
        constraint_values = [
            "@platforms//os:linux",
            "@platforms//cpu:aarch64",
        ],
    )

    dart_code_asset(
        name = "bundle_test_asset",
        asset_id = "package:bundle_test/asset.dart",
        link_mode = "dynamic_loading_bundle",
        shared_library = "//dart/tests/cc_fixture:empty_shared",
        tags = ["manual"],
    )

    dart_binary(
        name = "bundle_plain_exe",
        compile_mode = "exe",
        data = ["bin/bundle_data.txt"],
        main = "bin/bundle_hello.dart",
        tags = ["manual"],
    )
    dart_binary_bundle(
        name = "bundle_plain_exe_bundle",
        binary = ":bundle_plain_exe",
        tags = ["manual"],
    )
    dart_binary_bundle(
        name = "bundle_plain_exe_with_data_bundle",
        binary = ":bundle_plain_exe",
        include_data = True,
        tags = ["manual"],
    )

    dart_binary(
        name = "bundle_plain_aot",
        compile_mode = "aot-snapshot",
        main = "bin/bundle_hello.dart",
        tags = ["manual"],
    )
    dart_binary_bundle(
        name = "bundle_plain_aot_bundle",
        binary = ":bundle_plain_aot",
        tags = ["manual"],
    )

    dart_binary(
        name = "bundle_asset_exe",
        code_assets = [":bundle_test_asset"],
        compile_mode = "exe",
        main = "bin/bundle_hello.dart",
        tags = ["manual"],
    )
    dart_binary_bundle(
        name = "bundle_asset_exe_bundle",
        binary = ":bundle_asset_exe",
        tags = ["manual"],
    )

    dart_binary(
        name = "bundle_asset_aot",
        code_assets = [":bundle_test_asset"],
        compile_mode = "aot-snapshot",
        main = "bin/bundle_hello.dart",
        tags = ["manual"],
    )
    dart_binary_bundle(
        name = "bundle_asset_aot_bundle",
        binary = ":bundle_asset_aot",
        tags = ["manual"],
    )

    dart_binary(
        name = "bundle_kernel_bin",
        compile_mode = "kernel",
        main = "bin/bundle_hello.dart",
        tags = ["manual"],
    )
    dart_binary_bundle(
        name = "bundle_kernel_fails",
        binary = ":bundle_kernel_bin",
        tags = ["manual"],
    )

    dart_binary(
        name = "bundle_jit_bin",
        compile_mode = "jit-snapshot",
        main = "bin/bundle_hello.dart",
        tags = ["manual"],
    )
    dart_binary_bundle(
        name = "bundle_jit_fails",
        binary = ":bundle_jit_bin",
        tags = ["manual"],
    )

    dart_binary(
        name = "bundle_auto_bin",
        compile_mode = "auto",
        main = "bin/bundle_hello.dart",
        tags = ["manual"],
    )
    dart_binary_bundle(
        name = "bundle_auto_bundle",
        binary = ":bundle_auto_bin",
        tags = ["manual"],
    )

    platform_bundle(
        name = "bundle_asset_exe_arm64",
        platform = ":bundle_linux_arm64",
        target = ":bundle_asset_exe_bundle",
        tags = ["manual"],
    )

    _plain_exe_bundle_test(
        name = "bundle_plain_exe_analysis_test",
        size = "small",
        target_under_test = ":bundle_plain_exe_bundle",
    )
    _aot_plain_bundle_test(
        name = "bundle_plain_aot_analysis_test",
        size = "small",
        target_under_test = ":bundle_plain_aot_bundle",
    )
    _asset_exe_bundle_test(
        name = "bundle_asset_exe_analysis_test",
        size = "small",
        target_under_test = ":bundle_asset_exe_bundle",
    )
    _include_data_bundle_test(
        name = "bundle_include_data_analysis_test",
        size = "small",
        target_under_test = ":bundle_plain_exe_with_data_bundle",
    )
    _refused_mode_test(
        name = "bundle_kernel_refused_test",
        size = "small",
        target_under_test = ":bundle_kernel_fails",
    )
    _refused_mode_test(
        name = "bundle_jit_refused_test",
        size = "small",
        target_under_test = ":bundle_jit_fails",
    )
    _refused_auto_fastbuild_test(
        name = "bundle_auto_fastbuild_refused_test",
        size = "small",
        target_under_test = ":bundle_auto_bundle",
    )
    _auto_opt_succeeds_test(
        name = "bundle_auto_opt_succeeds_test",
        size = "small",
        target_under_test = ":bundle_auto_bundle",
    )
    _cross_arm64_bundle_test(
        name = "bundle_cross_arm64_exe_test",
        size = "small",
        target_compatible_with = ["@platforms//os:linux"],
        target_under_test = ":bundle_asset_exe_bundle",
    )
    _cross_arm64_bundle_test(
        name = "bundle_cross_arm64_aot_test",
        size = "small",
        expect_runtime = True,
        target_compatible_with = ["@platforms//os:linux"],
        target_under_test = ":bundle_asset_aot_bundle",
    )

    native.test_suite(
        name = name,
        tests = [
            ":bundle_plain_exe_analysis_test",
            ":bundle_plain_aot_analysis_test",
            ":bundle_asset_exe_analysis_test",
            ":bundle_include_data_analysis_test",
            ":bundle_kernel_refused_test",
            ":bundle_jit_refused_test",
            ":bundle_auto_fastbuild_refused_test",
            ":bundle_auto_opt_succeeds_test",
            ":bundle_cross_arm64_exe_test",
            ":bundle_cross_arm64_aot_test",
        ],
    )
