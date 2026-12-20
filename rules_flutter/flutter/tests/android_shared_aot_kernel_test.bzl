"""Analysis tests for sharing one Android AOT kernel across ABIs (#794)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:defs.bzl", "flutter_application")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:flutter_android_application.bzl", "flutter_android_bundle_internal")
load(":aot_kernel_inspect.bzl", "AotKernelInspectInfo", "aot_kernel_inspect_aspect")

visibility(["//flutter/tests/..."])

_MAIN = "lib/language_version_main.dart"
_PACKAGE = "shared_aot_kernel_fixture"
_PROFILE_FLAG = str(Label("//flutter:profile"))

_DEFAULT_DBG = {
    "//command_line_option:compilation_mode": "dbg",
    _PROFILE_FLAG: False,
}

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

_BundleKernelInspectInfo = provider(
    doc = "Actions collected across Android bundles, their application, shared AOT kernel, and mappings.",
    fields = {
        "app_actions": "List of actions registered by `_flutter_application_rule`.",
        "kernel_actions": "List of actions registered by `_flutter_aot_kernel`.",
        "mapping_actions": "List of actions registered by `_flutter_aot_mapping`.",
    },
)

def _bundle_kernel_inspect_impl(target, ctx):
    app_actions = []
    kernel_actions = []
    mapping_actions = []
    if ctx.rule.kind == "_flutter_aot_mapping":
        mapping_actions = list(target.actions)
    elif ctx.rule.kind == "_flutter_aot_kernel":
        kernel_actions = list(target.actions)
        mappings = getattr(ctx.rule.attr, "mappings", None)
        if type(mappings) == "list":
            for dep in mappings:
                if _BundleKernelInspectInfo in dep:
                    mapping_actions.extend(dep[_BundleKernelInspectInfo].mapping_actions)
        elif mappings != None and _BundleKernelInspectInfo in mappings:
            mapping_actions = list(mappings[_BundleKernelInspectInfo].mapping_actions)
    elif ctx.rule.kind == "_flutter_application_rule":
        app_actions = list(target.actions)
        aot_kernel = getattr(ctx.rule.attr, "aot_kernel", None)
        if type(aot_kernel) == "list":
            aot_kernel = aot_kernel[0] if aot_kernel else None
        if aot_kernel != None and _BundleKernelInspectInfo in aot_kernel:
            info = aot_kernel[_BundleKernelInspectInfo]
            kernel_actions = list(info.kernel_actions)
            mapping_actions = list(info.mapping_actions)
    elif ctx.rule.kind in ("flutter_android_bundle_internal", "flutter_android_variant_bundle"):
        app = getattr(ctx.rule.attr, "application", None)
        if type(app) == "list":
            app = app[0] if app else None
        if app != None and _BundleKernelInspectInfo in app:
            info = app[_BundleKernelInspectInfo]
            app_actions = list(info.app_actions)
            kernel_actions = list(info.kernel_actions)
            mapping_actions = list(info.mapping_actions)
    elif ctx.rule.kind == "_bundle_group":
        for dep in ctx.rule.attr.bundles:
            if _BundleKernelInspectInfo in dep:
                info = dep[_BundleKernelInspectInfo]
                app_actions.extend(info.app_actions)
                kernel_actions.extend(info.kernel_actions)
                mapping_actions.extend(info.mapping_actions)
    return [_BundleKernelInspectInfo(
        app_actions = app_actions,
        kernel_actions = kernel_actions,
        mapping_actions = mapping_actions,
    )]

_bundle_kernel_inspect_aspect = aspect(
    attr_aspects = ["bundles", "application", "aot_kernel", "mappings"],
    implementation = _bundle_kernel_inspect_impl,
)

def _bundle_group_impl(_ctx):
    return []

_bundle_group = rule(
    implementation = _bundle_group_impl,
    attrs = {"bundles": attr.label_list(mandatory = True)},
    doc = "Groups Android bundles so one aspect invocation inspects their shared AOT kernel.",
)

def _unique_by_output(actions):
    by_out = {}
    for a in actions:
        outs = a.outputs.to_list()
        if outs:
            by_out[outs[0].path] = a
    return by_out

def _bundle_shared_kernel_test_impl(ctx):
    """Android bundles with `flutter_mode = "release"` from `-c dbg` share one AOT kernel across ABIs."""
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[_BundleKernelInspectInfo]

    app_kernels = _unique_by_output([a for a in info.app_actions if a.mnemonic == "FlutterKernelCompile"])
    asserts.equals(
        env,
        [],
        sorted(app_kernels.keys()),
        "flutter_mode=release bundles must not run FlutterKernelCompile per ABI",
    )

    kernels = _unique_by_output([a for a in info.kernel_actions if a.mnemonic == "FlutterKernelCompile"])
    asserts.equals(
        env,
        1,
        len(kernels),
        "expected exactly one shared FlutterKernelCompile action, got %s" % sorted(kernels.keys()),
    )
    kernel_path = sorted(kernels.keys())[0] if kernels else None
    if kernel_path:
        kernel = kernels[kernel_path]
        argv_str = " ".join(kernel.argv)
        asserts.true(
            env,
            kernel_path.endswith("_android_aot_kernel.dill"),
            "expected *_android_aot_kernel.dill output, got %s" % kernel_path,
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
        if ctx.attr.expected_define == "dart.vm.product=true":
            asserts.false(
                env,
                "dart.vm.profile=true" in argv_str,
                "unexpected dart.vm.profile=true in release kernel argv %s" % argv_str,
            )

    aots = _unique_by_output([a for a in info.app_actions if a.mnemonic == "FlutterAotElf"])
    asserts.equals(
        env,
        len(ctx.attr.expected_snapshot_substrs),
        len(aots),
        "expected %d FlutterAotElf actions, got %s" % (len(ctx.attr.expected_snapshot_substrs), sorted(aots.keys())),
    )
    aot_list = [aots[k] for k in sorted(aots.keys())]
    for substr in ctx.attr.expected_snapshot_substrs:
        asserts.true(
            env,
            any([substr in a.argv[0] for a in aot_list]),
            "expected %r in some FlutterAotElf gen_snapshot path: %s" % (substr, [a.argv[0] for a in aot_list]),
        )
    if kernel_path:
        for aot in aot_list:
            input_paths = [f.path for f in aot.inputs.to_list()]
            asserts.true(
                env,
                kernel_path in input_paths,
                "expected %s in FlutterAotElf (%s) inputs, got %s" % (
                    kernel_path,
                    aot.argv[0],
                    [p for p in input_paths if p.endswith(".dill")],
                ),
            )

    merges = _unique_by_output([a for a in info.kernel_actions if a.mnemonic == "FlutterAotMapping"])
    if ctx.attr.expect_native_assets:
        asserts.equals(env, 1, len(merges), "expected 1 FlutterAotMapping action, got %d" % len(merges))
        if merges:
            merge = merges[sorted(merges.keys())[0]]
            merge_inputs = [f for f in merge.inputs.to_list() if f.basename.endswith(".native_assets.json")]
            asserts.equals(
                env,
                ctx.attr.expected_mapping_count,
                len(merge_inputs),
                "expected %d per-ABI native_assets.json inputs to FlutterAotMapping, got %s" % (
                    ctx.attr.expected_mapping_count,
                    [f.path for f in merge_inputs],
                ),
            )
            if ctx.attr.expect_same_config_as_aot and kernel_path and len(aot_list) == 1 and len(merge_inputs) == 1:
                aot_cfg = aot_list[0].outputs.to_list()[0].path.split("/")[1]
                asserts.equals(
                    env,
                    aot_cfg,
                    kernel_path.split("/")[1],
                    "single-ABI kernel should compile in the selected ABI config",
                )
                asserts.equals(
                    env,
                    aot_cfg,
                    merge_inputs[0].path.split("/")[1],
                    "single-ABI mapping should run in the selected ABI config",
                )
    else:
        asserts.equals(env, {}, merges, "assetless app mapping must skip FlutterAotMapping actions")
        writes = _unique_by_output([a for a in info.mapping_actions if a.mnemonic == "FileWrite"])
        asserts.equals(
            env,
            ctx.attr.expected_mapping_count,
            len(writes),
            "expected %d unique per-ABI mapping FileWrite actions, got %s" % (
                ctx.attr.expected_mapping_count,
                sorted(writes.keys()),
            ),
        )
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

_bundle_shared_kernel_test = analysistest.make(
    _bundle_shared_kernel_test_impl,
    attrs = {
        "expect_native_assets": attr.bool(mandatory = True),
        "expect_same_config_as_aot": attr.bool(default = False),
        "expected_define": attr.string(mandatory = True),
        "expected_mapping_count": attr.int(mandatory = True),
        "expected_snapshot_substrs": attr.string_list(mandatory = True),
    },
    config_settings = _DEFAULT_DBG,
    extra_target_under_test_aspects = [_bundle_kernel_inspect_aspect],
)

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
    add("release_linux_direct", _linux_no_shared_kernel_test, ":_shared_aot_app", target_compatible_with = ["@platforms//os:linux"])

    mode_bundles = []
    for abi in ("armeabi-v7a", "arm64-v8a", "x86_64"):
        bundle_name = "_shared_aot_mode_bundle_" + abi.replace("-", "_")
        flutter_android_bundle_internal(
            name = bundle_name,
            android_abi = abi,
            application = ":_shared_aot_app",
            flutter_mode = "release",
            tags = ["manual"],
        )
        mode_bundles.append(":" + bundle_name)
    _bundle_group(
        name = "_shared_aot_mode_bundles",
        bundles = mode_bundles,
        tags = ["manual"],
    )
    add(
        "flutter_mode_release_shared_kernel",
        _bundle_shared_kernel_test,
        ":_shared_aot_mode_bundles",
        expect_native_assets = False,
        expected_define = "dart.vm.product=true",
        expected_mapping_count = 3,
        expected_snapshot_substrs = ["android-arm/", "android-arm64/", "android-x64/"],
    )

    flutter_android_bundle_internal(
        name = "_shared_aot_native_x64_bundle",
        android_abi = "x86_64",
        android_aot_abis = ["x86_64"],
        application = ":_shared_aot_native_app",
        flutter_mode = "release",
        tags = ["manual"],
    )
    add(
        "narrowed_x64_native_kernel",
        _bundle_shared_kernel_test,
        ":_shared_aot_native_x64_bundle",
        expect_native_assets = True,
        expect_same_config_as_aot = True,
        expected_define = "dart.vm.product=true",
        expected_mapping_count = 1,
        expected_snapshot_substrs = ["android-x64/"],
    )

    two_abi_bundles = []
    for abi in ("arm64-v8a", "x86_64"):
        bundle_name = "_shared_aot_native_two_bundle_" + abi.replace("-", "_")
        flutter_android_bundle_internal(
            name = bundle_name,
            android_abi = abi,
            android_aot_abis = ["arm64-v8a", "x86_64"],
            application = ":_shared_aot_native_app",
            flutter_mode = "release",
            tags = ["manual"],
        )
        two_abi_bundles.append(":" + bundle_name)
    _bundle_group(
        name = "_shared_aot_native_two_bundles",
        bundles = two_abi_bundles,
        tags = ["manual"],
    )
    add(
        "narrowed_two_abi_native_kernel",
        _bundle_shared_kernel_test,
        ":_shared_aot_native_two_bundles",
        expect_native_assets = True,
        expected_define = "dart.vm.product=true",
        expected_mapping_count = 2,
        expected_snapshot_substrs = ["android-arm64/", "android-x64/"],
    )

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
