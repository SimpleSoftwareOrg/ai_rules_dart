"""Analysis tests for Android seed kernel (`FlutterSeedKernel`) and `flutter_stock_dev_seed_apk`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:defs.bzl", "flutter_application")
load("//flutter/internal:dev_files.bzl", "STOCK_DEV_SEED_APK_GROUP", "flutter_dev_files")
load("//flutter/private:flutter_android_application.bzl", "flutter_android_bundle_internal")
load("//flutter/private:flutter_application.bzl", "SEED_KERNEL_EXECUTION_REQUIREMENTS")
load("//flutter/private/android_model:rules.bzl", "rdf_apk")

visibility(["//flutter/tests/..."])

_ANDROID_DBG = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:platforms": str(Label("//flutter/platforms:android_x64")),
}
_ANDROID_OPT = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:platforms": str(Label("//flutter/platforms:android_x64")),
}
_HOST_DBG = {
    "//command_line_option:compilation_mode": "dbg",
}

def _probe_impl(ctx):
    return [ctx.attr.dep[OutputGroupInfo]]

_aspect_probe = rule(
    implementation = _probe_impl,
    attrs = {"dep": attr.label(aspects = [flutter_dev_files], mandatory = True)},
    doc = "Applies `flutter_dev_files` to `dep`.",
)

def _wrapper_impl(ctx):
    return [DefaultInfo(files = ctx.attr.dep[DefaultInfo].files)]

_apk_wrapper = rule(
    implementation = _wrapper_impl,
    attrs = {"dep": attr.label(mandatory = True)},
    doc = "Wraps an APK target to verify aspect forwarding of `flutter_stock_dev_seed_apk`.",
)

def _seed_kernel_uncached_test_impl(ctx):
    env = unittest.begin(ctx)
    for key in ("no-remote", "no-cache"):
        asserts.equals(
            env,
            "1",
            SEED_KERNEL_EXECUTION_REQUIREMENTS.get(key),
            "FlutterSeedKernel lacks `%s`: %s" % (key, SEED_KERNEL_EXECUTION_REQUIREMENTS),
        )
    return unittest.end(env)

_seed_kernel_uncached_test = unittest.make(_seed_kernel_uncached_test_impl)

def _android_debug_seed_kernel_test_impl(ctx):
    """Debug Android `flutter_application` registers `FlutterSeedKernel` in `seed_kernel` only."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterSeedKernel"]
    asserts.equals(env, 1, len(actions), "expected one FlutterSeedKernel action")
    action = actions[0]
    asserts.true(env, any([f.basename.endswith("_seed.dill") for f in action.outputs.to_list()]))

    default_basenames = [f.basename for f in target[DefaultInfo].files.to_list()]
    asserts.false(
        env,
        any([b.endswith("_seed.dill") for b in default_basenames]),
        "DefaultInfo must not include seed kernel: %s" % default_basenames,
    )
    seed_group = target[OutputGroupInfo].seed_kernel.to_list()
    asserts.equals(env, 1, len(seed_group))
    asserts.true(env, seed_group[0].basename.endswith("_seed.dill"))
    return analysistest.end(env)

_android_debug_seed_kernel_test = analysistest.make(
    _android_debug_seed_kernel_test_impl,
    config_settings = _ANDROID_DBG,
)

def _no_seed_kernel_action_impl(ctx):
    """Non-Android and release builds do not register `FlutterSeedKernel`."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterSeedKernel"]
    asserts.equals(env, [], actions)
    asserts.false(env, hasattr(target[OutputGroupInfo], "seed_kernel"))
    return analysistest.end(env)

_host_debug_no_seed_kernel_test = analysistest.make(
    _no_seed_kernel_action_impl,
    config_settings = _HOST_DBG,
)

_android_release_no_seed_kernel_test = analysistest.make(
    _no_seed_kernel_action_impl,
    config_settings = _ANDROID_OPT,
)

def _bundle_seed_kernel_test_impl(ctx):
    """Debug `flutter_android_bundle` forwards `debug_seed_kernel`."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    files = target[OutputGroupInfo].debug_seed_kernel.to_list()
    asserts.equals(env, 1, len(files))
    asserts.true(env, files[0].basename.endswith("_seed.dill"))
    return analysistest.end(env)

_bundle_seed_kernel_test = analysistest.make(
    _bundle_seed_kernel_test_impl,
    config_settings = _HOST_DBG,
)

def _bundle_profile_no_seed_kernel_test_impl(ctx):
    """Profile `flutter_android_bundle` emits an empty `debug_seed_kernel` group."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, [], target[OutputGroupInfo].debug_seed_kernel.to_list())
    return analysistest.end(env)

_bundle_profile_no_seed_kernel_test = analysistest.make(
    _bundle_profile_no_seed_kernel_test_impl,
    config_settings = _HOST_DBG,
)

def _apk_seed_group_test_impl(ctx):
    """`rdf_apk` keeps `seed_apk` out of `DefaultInfo` and exposes it in `flutter_stock_dev_seed_apk`."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    default_files = [f.basename for f in target[DefaultInfo].files.to_list()]
    asserts.equals(env, ["_seed_apk_plain.apk"], default_files)
    seed_files = sorted([f.basename for f in getattr(target[OutputGroupInfo], STOCK_DEV_SEED_APK_GROUP).to_list()])
    asserts.equals(env, ["_seed_apk_only.apk", "_seed_apk_seed.dill"], seed_files)
    return analysistest.end(env)

_apk_seed_group_test = analysistest.make(
    _apk_seed_group_test_impl,
    config_settings = _HOST_DBG,
)

def _aspect_seed_group_test_impl(ctx):
    """`flutter_dev_files` exposes `flutter_stock_dev_seed_apk` directly on `rdf_apk` and through wrappers."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    seed_files = sorted([f.basename for f in getattr(target[OutputGroupInfo], STOCK_DEV_SEED_APK_GROUP).to_list()])
    asserts.equals(env, ["_seed_apk_only.apk", "_seed_apk_seed.dill"], seed_files)
    return analysistest.end(env)

_aspect_seed_group_test = analysistest.make(
    _aspect_seed_group_test_impl,
    config_settings = _HOST_DBG,
)

def android_seed_apk_test_suite(name):
    """Declares analysis tests for Android seed kernel and `flutter_stock_dev_seed_apk`.

    Args:
      name: The test_suite name.
    """
    flutter_application(
        name = "_seed_apk_app",
        package_name = "inputs_fixture",
        main = "lib/language_version_main.dart",
        deps = ["//flutter/tests/registrant_twin_fixture/app"],
        tags = ["manual"],
    )
    _android_debug_seed_kernel_test(
        name = name + "_android_debug_seed_kernel",
        target_under_test = ":_seed_apk_app",
    )
    _host_debug_no_seed_kernel_test(
        name = name + "_host_debug_no_seed_kernel",
        target_under_test = ":_seed_apk_app",
    )
    _android_release_no_seed_kernel_test(
        name = name + "_android_release_no_seed_kernel",
        target_under_test = ":_seed_apk_app",
    )

    flutter_android_bundle_internal(
        name = "_seed_apk_bundle",
        android_abi = "x86_64",
        application = ":_seed_apk_app",
        flutter_mode = "debug",
        tags = ["manual"],
    )
    _bundle_seed_kernel_test(
        name = name + "_bundle_seed_kernel",
        target_under_test = ":_seed_apk_bundle",
    )
    flutter_android_bundle_internal(
        name = "_seed_apk_profile_bundle",
        android_abi = "x86_64",
        application = ":_seed_apk_app",
        flutter_mode = "profile",
        tags = ["manual"],
    )
    _bundle_profile_no_seed_kernel_test(
        name = name + "_bundle_profile_no_seed_kernel",
        target_under_test = ":_seed_apk_profile_bundle",
    )

    native.genrule(name = "_seed_apk_seed_dill", outs = ["_seed_apk_seed.dill"], cmd = "echo seed > $@", tags = ["manual"])
    rdf_apk(
        name = "_seed_apk_only",
        min_sdk = 24,
        stored_overlays = {":_seed_apk_seed_dill": "assets/flutter_assets/kernel_blob.bin"},
        tool = "//flutter/private/tools:android_bundle",
        tags = ["manual"],
    )
    rdf_apk(
        name = "_seed_apk_plain",
        min_sdk = 24,
        seed_apk = ":_seed_apk_only",
        seed_kernel = ":_seed_apk_seed_dill",
        tool = "//flutter/private/tools:android_bundle",
        tags = ["manual"],
    )
    _apk_seed_group_test(
        name = name + "_apk_seed_group",
        target_under_test = ":_seed_apk_plain",
    )
    _aspect_probe(
        name = "_seed_apk_direct_probe",
        dep = ":_seed_apk_plain",
        tags = ["manual"],
    )
    _aspect_seed_group_test(
        name = name + "_aspect_direct_seed_group",
        target_under_test = ":_seed_apk_direct_probe",
    )
    _apk_wrapper(
        name = "_seed_apk_wrapper",
        dep = ":_seed_apk_plain",
        tags = ["manual"],
    )
    _aspect_probe(
        name = "_seed_apk_wrapper_probe",
        dep = ":_seed_apk_wrapper",
        tags = ["manual"],
    )
    _aspect_seed_group_test(
        name = name + "_aspect_wrapper_seed_group",
        target_under_test = ":_seed_apk_wrapper_probe",
    )

    _seed_kernel_uncached_test(name = name + "_uncached")

    native.test_suite(
        name = name,
        tests = [
            name + "_uncached",
            name + "_android_debug_seed_kernel",
            name + "_host_debug_no_seed_kernel",
            name + "_android_release_no_seed_kernel",
            name + "_bundle_seed_kernel",
            name + "_bundle_profile_no_seed_kernel",
            name + "_apk_seed_group",
            name + "_aspect_direct_seed_group",
            name + "_aspect_wrapper_seed_group",
        ],
    )
