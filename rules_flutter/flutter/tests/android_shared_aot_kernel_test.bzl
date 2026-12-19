"""Analysis tests for sharing one Android AOT kernel across ABIs (#794)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:defs.bzl", "flutter_application")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load(":aot_kernel_inspect.bzl", "AotKernelInspectInfo", "aot_kernel_inspect_aspect")

visibility(["//flutter/tests/..."])

_MAIN = "lib/language_version_main.dart"
_PACKAGE = "shared_aot_kernel_fixture"
_PROFILE_FLAG = str(Label("//flutter:profile"))

_ANDROID_RELEASE_ARM64 = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:platforms": str(Label("//flutter/platforms:android_arm64")),
    _PROFILE_FLAG: False,
}

_ANDROID_RELEASE_ARM = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:platforms": str(Label("//flutter/platforms:android_arm")),
    _PROFILE_FLAG: False,
}

_ANDROID_RELEASE_X64 = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:platforms": str(Label("//flutter/platforms:android_x64")),
    _PROFILE_FLAG: False,
}

_ANDROID_PROFILE_ARM = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:platforms": str(Label("//flutter/platforms:android_arm")),
    _PROFILE_FLAG: True,
}

_ANDROID_PROFILE_ARM64 = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:platforms": str(Label("//flutter/platforms:android_arm64")),
    _PROFILE_FLAG: True,
}

_ANDROID_DBG = {
    "//command_line_option:compilation_mode": "dbg",
    "//command_line_option:platforms": str(Label("//flutter/platforms:android_arm64")),
    _PROFILE_FLAG: False,
}

_LINUX_RELEASE = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
    _PROFILE_FLAG: False,
}

def _actions(env, mnemonic):
    return [a for a in analysistest.target_actions(env) if a.mnemonic == mnemonic]

def _shared_aot_app_test_impl(ctx):
    """Android opt/profile `flutter_application` skips FlutterKernelCompile and reads `_android_aot_kernel.dill`."""
    env = analysistest.begin(ctx)
    asserts.equals(
        env,
        [],
        _actions(env, "FlutterKernelCompile"),
        "Android %s app must not run FlutterKernelCompile per ABI" % ctx.attr.expected_mode,
    )
    aots = _actions(env, "FlutterAotElf")
    asserts.equals(env, 1, len(aots), "expected one FlutterAotElf action")
    if aots:
        inputs = [f.basename for f in aots[0].inputs.to_list()]
        asserts.true(
            env,
            any([b.endswith("_android_aot_kernel.dill") for b in inputs]),
            "expected shared *_android_aot_kernel.dill in FlutterAotElf inputs, got %s" % inputs,
        )
        asserts.true(
            env,
            ctx.attr.expected_snapshot_substr in aots[0].argv[0],
            "expected %r in gen_snapshot path %s" % (ctx.attr.expected_snapshot_substr, aots[0].argv[0]),
        )
    app_info = analysistest.target_under_test(env)[FlutterApplicationInfo]
    asserts.equals(env, ctx.attr.expected_mode, app_info.mode)
    asserts.true(env, app_info.aot_output != None, "expected aot_output")
    asserts.equals(env, None, app_info.kernel_dill)
    return analysistest.end(env)

def _shared_kernel_target_test_impl(ctx):
    """`_android_aot_kernel` compiles once with owning registrant path, version defines, and product/profile flags."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    kernels = [a for a in target[AotKernelInspectInfo].kernel_actions if a.mnemonic == "FlutterKernelCompile"]
    asserts.equals(env, 1, len(kernels), "expected one FlutterKernelCompile action on _android_aot_kernel")
    if kernels:
        kernel = kernels[0]
        argv_str = " ".join(kernel.argv)
        inputs = [f.basename for f in kernel.inputs.to_list()]
        asserts.true(
            env,
            any([b == ctx.attr.expected_registrant for b in inputs]),
            "expected owning registrant %r in kernel inputs, got %s" % (ctx.attr.expected_registrant, inputs),
        )
        asserts.false(
            env,
            any(["_android_aot_kernel_plugin_registrant.dart" in b for b in inputs]),
            "registrant must not carry _android_aot_kernel suffix: %s" % inputs,
        )
        asserts.true(
            env,
            any([b.endswith(".version.defines") for b in inputs]),
            "expected .version.defines input to shared kernel, got %s" % inputs,
        )
        asserts.true(
            env,
            "--target-os" in kernel.argv and "android" in kernel.argv,
            "expected --target-os android in %r" % (kernel.argv,),
        )
        asserts.true(
            env,
            ctx.attr.expected_define in argv_str,
            "expected %r in shared kernel argv %s" % (ctx.attr.expected_define, argv_str),
        )
        asserts.true(
            env,
            any([a == "--native-assets" for a in kernel.argv]),
            "expected --native-assets in %r" % (kernel.argv,),
        )
        asserts.true(
            env,
            any([b.endswith("_android_aot_kernel.native_assets.json") for b in inputs]),
            "expected *_android_aot_kernel.native_assets.json in kernel inputs: %s" % inputs,
        )

    merges = [a for a in target[AotKernelInspectInfo].kernel_actions if a.mnemonic == "FlutterAotMapping"]
    if ctx.attr.expect_native_assets:
        asserts.equals(env, 1, len(merges), "expected 1 FlutterAotMapping action merging the 3 Android ABIs, got %d" % len(merges))
        if merges:
            merge_inputs = [f.basename for f in merges[0].inputs.to_list()]
            asserts.equals(
                env,
                3,
                len([b for b in merge_inputs if b.endswith(".native_assets.json")]),
                "expected 3 per-ABI native_assets.json inputs to FlutterAotMapping, got %s" % merge_inputs,
            )
    else:
        asserts.equals(env, [], merges, "assetless app mapping must skip FlutterAotMapping actions")
        writes = [a for a in target[AotKernelInspectInfo].mapping_actions if a.mnemonic == "FileWrite"]
        asserts.equals(env, 3, len(writes), "assetless app mapping must use 3 static FileWrite actions, got %d" % len(writes))
    return analysistest.end(env)

def _debug_no_shared_kernel_test_impl(ctx):
    """Android `-c dbg` keeps `aot_kernel = None` and modular compilation."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, [], _actions(env, "FlutterKernelCompile"), "debug must not run FlutterKernelCompile")
    asserts.equals(env, [], _actions(env, "FlutterAotElf"), "debug must not run FlutterAotElf")
    asserts.equals(env, [], target[AotKernelInspectInfo].kernel_actions, "debug must not depend on _android_aot_kernel")
    asserts.true(env, len(_actions(env, "DartKernelLink")) == 1, "expected modular DartKernelLink in debug")
    return analysistest.end(env)

def _linux_no_shared_kernel_test_impl(ctx):
    """Non-Android `flutter_application` keeps compiling its own kernel."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, 1, len(_actions(env, "FlutterKernelCompile")), "Linux opt must keep its own FlutterKernelCompile")
    asserts.equals(env, 1, len(_actions(env, "FlutterAotElf")), "expected FlutterAotElf")
    asserts.equals(env, [], target[AotKernelInspectInfo].kernel_actions, "Linux must not depend on _android_aot_kernel")
    return analysistest.end(env)

def _internal_hygiene_test_impl(ctx):
    """Macro-generated `_android_aot_mapping` and `_android_aot_kernel` stay private and manual."""
    env = unittest.begin(ctx)
    asserts.equals(env, [], ctx.attr.problems, "\n".join(ctx.attr.problems))
    return unittest.end(env)

_APP_TEST_ATTRS = {
    "expected_mode": attr.string(mandatory = True),
    "expected_snapshot_substr": attr.string(mandatory = True),
}
_KERNEL_TEST_ATTRS = {
    "expect_native_assets": attr.bool(mandatory = True),
    "expected_define": attr.string(mandatory = True),
    "expected_registrant": attr.string(mandatory = True),
}

_release_arm64_app_test = analysistest.make(_shared_aot_app_test_impl, attrs = _APP_TEST_ATTRS, config_settings = _ANDROID_RELEASE_ARM64)
_release_arm_app_test = analysistest.make(_shared_aot_app_test_impl, attrs = _APP_TEST_ATTRS, config_settings = _ANDROID_RELEASE_ARM)
_release_x64_app_test = analysistest.make(_shared_aot_app_test_impl, attrs = _APP_TEST_ATTRS, config_settings = _ANDROID_RELEASE_X64)
_profile_arm64_app_test = analysistest.make(_shared_aot_app_test_impl, attrs = _APP_TEST_ATTRS, config_settings = _ANDROID_PROFILE_ARM64)
_profile_arm_app_test = analysistest.make(_shared_aot_app_test_impl, attrs = _APP_TEST_ATTRS, config_settings = _ANDROID_PROFILE_ARM)

_release_kernel_test = analysistest.make(
    _shared_kernel_target_test_impl,
    attrs = _KERNEL_TEST_ATTRS,
    config_settings = _ANDROID_RELEASE_ARM64,
    extra_target_under_test_aspects = [aot_kernel_inspect_aspect],
)
_profile_kernel_test = analysistest.make(
    _shared_kernel_target_test_impl,
    attrs = _KERNEL_TEST_ATTRS,
    config_settings = _ANDROID_PROFILE_ARM,
    extra_target_under_test_aspects = [aot_kernel_inspect_aspect],
)

_debug_no_shared_kernel_test = analysistest.make(
    _debug_no_shared_kernel_test_impl,
    config_settings = _ANDROID_DBG,
    extra_target_under_test_aspects = [aot_kernel_inspect_aspect],
)
_linux_no_shared_kernel_test = analysistest.make(
    _linux_no_shared_kernel_test_impl,
    config_settings = _LINUX_RELEASE,
    extra_target_under_test_aspects = [aot_kernel_inspect_aspect],
)
_internal_hygiene_test = unittest.make(_internal_hygiene_test_impl, attrs = {"problems": attr.string_list(mandatory = True)})

def android_shared_aot_kernel_test_suite(name):
    """Declares analysis tests for Android multi-ABI shared AOT kernel compilation.

    Args:
      name: Name of the test_suite target.
    """
    flutter_application(
        name = "_shared_aot_app",
        build_name = "1.2.3",
        build_number = "45",
        main = _MAIN,
        package_name = _PACKAGE,
        tags = ["manual"],
        deps = [
            "//flutter/tests/registrant_twin_fixture/app",
            "//flutter/tests/registrant_twin_fixture/plugin",
        ],
    )
    flutter_application(
        name = "_shared_aot_native_app",
        build_name = "2.0.0",
        build_number = "9",
        main = _MAIN,
        package_name = _PACKAGE,
        tags = ["manual"],
        deps = [
            "//flutter/tests/modular_app_native_fixture:plugin",
            "//flutter/tests/registrant_twin_fixture/plugin",
        ],
    )

    tests = []

    def add(suffix, rule, target, **kwargs):
        t = "%s_%s" % (name, suffix)
        rule(name = t, size = "small", target_under_test = target, **kwargs)
        tests.append(":" + t)

    add("release_arm64_app", _release_arm64_app_test, ":_shared_aot_app", expected_mode = "release", expected_snapshot_substr = "android-arm64")
    add("release_arm_app", _release_arm_app_test, ":_shared_aot_app", expected_mode = "release", expected_snapshot_substr = "android-arm")
    add("release_x64_app", _release_x64_app_test, ":_shared_aot_app", expected_mode = "release", expected_snapshot_substr = "android-x64")
    add("profile_arm64_app", _profile_arm64_app_test, ":_shared_aot_app", expected_mode = "profile", expected_snapshot_substr = "android-arm64")
    add("profile_arm_app", _profile_arm_app_test, ":_shared_aot_app", expected_mode = "profile", expected_snapshot_substr = "android-arm")

    add(
        "release_kernel",
        _release_kernel_test,
        ":_shared_aot_app",
        expect_native_assets = False,
        expected_define = "dart.vm.product=true",
        expected_registrant = "_shared_aot_app_plugin_registrant.dart",
    )
    add(
        "profile_kernel",
        _profile_kernel_test,
        ":_shared_aot_app",
        expect_native_assets = False,
        expected_define = "dart.vm.profile=true",
        expected_registrant = "_shared_aot_app_plugin_registrant.dart",
    )
    add(
        "native_kernel",
        _release_kernel_test,
        ":_shared_aot_native_app",
        expect_native_assets = True,
        expected_define = "dart.vm.product=true",
        expected_registrant = "_shared_aot_native_app_plugin_registrant.dart",
    )

    add("debug_android_modular", _debug_no_shared_kernel_test, ":_shared_aot_app")
    add("release_linux_direct", _linux_no_shared_kernel_test, ":_shared_aot_app", target_compatible_with = HOST_COMPATIBLE)

    problems = []
    for suffix in ("_android_aot_mapping", "_android_aot_kernel"):
        target = "_shared_aot_app" + suffix
        r = native.existing_rule(target)
        if not r:
            problems.append("missing internal helper %s" % target)
        else:
            vis = [str(v) for v in (r.get("visibility") or [])]
            if not [v for v in vis if v.endswith("//visibility:private")]:
                problems.append("%s is not private: %s" % (target, vis))
            if "manual" not in (r.get("tags") or []):
                problems.append("%s is not manual" % target)
    hygiene = "%s_internal_hygiene" % name
    _internal_hygiene_test(name = hygiene, size = "small", problems = problems)
    tests.append(":" + hygiene)

    native.test_suite(name = name, tests = tests)
