"""Analysis and unit tests for Android `flutter_integration_test` profile mode and variant mapping."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:defs.bzl", "flutter_integration_test", "flutter_library")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load(
    "//flutter/private:flutter_integration_test_android.bzl",
    "ANDROID_APP_KWARG_KEYS",
    "merge_android_app_srcs",
    "resolve_android_integration_variant",
)
load("//flutter/private/android_model:rules.bzl", "RdfApkInfo")
load("//flutter/private/android_model:targets.bzl", "android_model_app")
load(":android_app_stub.bzl", "stub_android_app")
load(":aot_kernel_inspect.bzl", "AotKernelInspectInfo", "aot_kernel_inspect_aspect")
load(":test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_PACKAGE = "android_it_profile_fixture"
_MAIN = "lib/language_version_main.dart"
_HELPER_SRC = "lib/test_dep_stub.dart"
_DEPS = ["//flutter/tests/linux_integration_dep:flutter_test_dep"]

_DBG = {
    "//command_line_option:compilation_mode": "dbg",
    str(Label("//flutter:profile")): False,
}

_ANDROID_PROFILE = {
    "//command_line_option:compilation_mode": "opt",
    "//command_line_option:platforms": [str(Label("//flutter/platforms:android_x64"))],
    str(Label("//flutter:profile")): True,
}

_DEBUG_ONLY_MODEL = {
    "projects": {
        ":app": {
            "type": "application",
            "variants": {"debug": {}},
        },
    },
}

_FLAVORED_DEBUG_ONLY_MODEL = {
    "projects": {
        ":app": {
            "type": "application",
            "variants": {"devDebug": {}},
        },
    },
}

_STUB_INFO = {
    "model_label": "//:android_model.json",
    "pin_command": "bazel run //:android_pin",
}

def _pin_app(name, model, **kwargs):
    extra_tags = [t for t in (kwargs.get("tags") or []) if t != "manual"]
    rest = {k: v for k, v in kwargs.items() if k != "tags"}
    return android_model_app(
        name = name,
        model = model,
        info = _STUB_INFO,
        hub = "@nonexistent_hub//:",
        tags = ["manual"] + extra_tags,
        **rest
    )

def _debug_only_pin_app(name, **kwargs):
    return _pin_app(name, _DEBUG_ONLY_MODEL, **kwargs)

def _flavored_debug_only_pin_app(name, **kwargs):
    return _pin_app(name, _FLAVORED_DEBUG_ONLY_MODEL, **kwargs)

def _resolve_variant_unit_test_impl(ctx):
    env = unittest.begin(ctx)

    ok_cases = [
        ("debug", False, "debug"),
        ("devDebug", False, "devDebug"),
        ("profile", False, "profile"),
        ("devProfile", False, "devProfile"),
        ("release", False, "release"),
        ("debug", True, "profile"),
        ("devDebug", True, "devProfile"),
        ("freeDevDebug", True, "freeDevProfile"),
        ("profile", True, "profile"),
        ("devProfile", True, "devProfile"),
        ("freeDevProfile", True, "freeDevProfile"),
    ]
    for variant, profile, want in ok_cases:
        got = resolve_android_integration_variant(variant, profile)
        asserts.equals(env, None, got.error, "unexpected error for (%r, %r)" % (variant, profile))
        asserts.equals(env, want, got.variant, "variant for (%r, %r)" % (variant, profile))

    err_cases = [
        ("release", True, "release"),
        ("devRelease", True, "devRelease"),
        ("Debug", True, "Debug"),
        ("", True, 'got ""'),
    ]
    for variant, profile, expected_substr in err_cases:
        got = resolve_android_integration_variant(variant, profile)
        asserts.equals(env, None, got.variant, "expected None variant for (%r, %r)" % (variant, profile))
        asserts.true(env, got.error != None, "expected error for (%r, %r)" % (variant, profile))
        if got.error:
            asserts.true(env, expected_substr in got.error, "expected %r in %r" % (expected_substr, got.error))

    sel_err = resolve_android_integration_variant("debug", select({"//conditions:default": True}))
    asserts.equals(env, None, sel_err.variant)
    asserts.true(env, sel_err.error != None and "select()" in sel_err.error, "expected select() refusal, got %r" % sel_err.error)

    main_sel_err = merge_android_app_srcs(select({"//conditions:default": "a.dart"}), [], [])
    asserts.equals(env, None, main_sel_err.srcs)
    asserts.true(env, main_sel_err.error != None and "select()" in main_sel_err.error, "expected main select() refusal, got %r" % main_sel_err.error)

    main_none = merge_android_app_srcs(None, ["a.dart"], ["b.dart"])
    asserts.equals(env, None, main_none.error)
    asserts.equals(env, ["a.dart", "b.dart"], main_none.srcs)

    main_dedup = merge_android_app_srcs(":a.dart", ["a.dart"], ["b.dart"], resolve_label = lambda s: s.removeprefix(":"))
    asserts.equals(env, None, main_dedup.error)
    asserts.equals(env, ["a.dart", "b.dart"], main_dedup.srcs)

    for key in ("srcs", "main", "app_srcs", "pubspec", "pubspec_srcs", "pub_packages", "defines", "defines_files", "define_flagfiles", "dart_defines", "flavor", "native_deps"):
        asserts.true(env, key in ANDROID_APP_KWARG_KEYS, "%r must reach flutter_application" % key)
    asserts.false(
        env,
        "profile" in ANDROID_APP_KWARG_KEYS,
        "profile comes from the Android variant/configuration, not an attribute",
    )

    return unittest.end(env)

_resolve_variant_unit_test = unittest.make(_resolve_variant_unit_test_impl)

def _action(env, mnemonic):
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == mnemonic]
    asserts.equals(env, 1, len(actions), "expected one %s action, got %s" % (mnemonic, [a.mnemonic for a in actions]))
    return actions[0] if actions else None

def _expected_apk_variant_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    apk_info = target[RdfApkInfo]
    asserts.equals(
        env,
        "com.example.stub." + ctx.attr.expected_variant,
        apk_info.application_id,
    )
    return analysistest.end(env)

def _debug_app_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    app_info = target[FlutterApplicationInfo]
    asserts.true(env, app_info.is_debug, "expected debug FlutterApplicationInfo")
    asserts.equals(env, None, app_info.aot_output, "expected no AOT output in debug mode")
    asserts.true(env, app_info.kernel_dill != None, "expected kernel_dill in debug mode")
    asserts.equals(env, [], [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterKernelCompile"], "debug app must compile modularly, not whole-program")
    asserts.equals(env, [], [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterAotElf"], "unexpected AOT action in debug mode")
    _action(env, "DartKernelLink")
    entry_kernels = [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic == "DartKernel" and "--no-drop" in a.argv
    ]
    asserts.equals(env, 1, len(entry_kernels), "expected one modular entry DartKernel action")
    if entry_kernels:
        kernel = entry_kernels[0]
        req_argv = kernel.argv
        if "--closure-file" in req_argv:
            path = req_argv[req_argv.index("--closure-file") + 1]
            found = False
            for a in analysistest.target_actions(env):
                if a.content != None and [f for f in a.outputs.to_list() if f.path == path]:
                    req_argv = req_argv + a.content.split("\n")
                    found = True
                    break
            if not found:
                fail("no action writes %s" % path)
        argv = " ".join(req_argv)
        asserts.false(env, "dart.vm.profile=true" in argv, "unexpected dart.vm.profile in debug kernel")
        asserts.false(env, "dart.vm.product=true" in argv, "unexpected dart.vm.product in debug kernel")
        if ctx.attr.expected_flavor:
            asserts.true(env, "-DFLUTTER_APP_FLAVOR=" + ctx.attr.expected_flavor in req_argv, "expected flavor define in debug entry kernel: %s" % req_argv)
        inputs = [f.short_path for f in kernel.inputs.to_list()]
        for expected_input in ctx.attr.expected_inputs:
            asserts.true(env, any([p.endswith(expected_input) for p in inputs]), "expected %s in entry DartKernel inputs, got %s" % (expected_input, inputs))
        for excluded in ctx.attr.excluded_argv_substrings:
            asserts.false(env, excluded in argv, "unexpected %s in entry DartKernel argv: %s" % (excluded, argv))
    return analysistest.end(env)

def _profile_app_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    app_info = target[FlutterApplicationInfo]
    asserts.false(env, app_info.is_debug, "expected non-debug FlutterApplicationInfo")
    asserts.true(env, app_info.aot_output != None, "expected AOT output in profile mode")
    asserts.equals(env, None, app_info.kernel_dill, "expected no kernel_dill in profile mode")
    asserts.equals(
        env,
        [],
        [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterKernelCompile"],
        "Android profile app must consume the shared _android_aot_kernel instead of compiling per ABI",
    )
    kernels = [a for a in target[AotKernelInspectInfo].kernel_actions if a.mnemonic == "FlutterKernelCompile"]
    asserts.equals(env, 1, len(kernels), "expected one shared FlutterKernelCompile action, got %s" % kernels)
    if kernels:
        kernel = kernels[0]
        argv = " ".join(kernel.argv)
        asserts.true(env, "/flutter_patched_sdk/" in argv, "expected non-product platform kernel")
        asserts.false(env, "/flutter_patched_sdk_product/" in argv, "unexpected product platform kernel")
        asserts.true(env, "dart.vm.profile=true" in argv, "expected dart.vm.profile=true define")
        asserts.false(env, "dart.vm.product=true" in argv, "unexpected dart.vm.product=true define")
        if ctx.attr.expected_flavor:
            asserts.true(env, "-DFLUTTER_APP_FLAVOR=" + ctx.attr.expected_flavor in kernel.argv, "expected flavor define in profile kernel: %s" % kernel.argv)
    aot = _action(env, "FlutterAotElf")
    if aot:
        asserts.true(env, "_profile/" in aot.argv[0], "expected profile gen_snapshot, got %s" % aot.argv[0])
        aot_inputs = [f.basename for f in aot.inputs.to_list()]
        asserts.true(
            env,
            any([b.endswith("_android_aot_kernel.dill") for b in aot_inputs]),
            "expected shared _android_aot_kernel.dill input to FlutterAotElf, got %s" % aot_inputs,
        )
    return analysistest.end(env)

def _bootstrap_file_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    files = tut[DefaultInfo].files.to_list()
    asserts.equals(env, 1, len(files))
    asserts.true(
        env,
        files[0].basename.endswith("_bootstrap.dart"),
        "expected Android bootstrap file, got %r" % files[0].basename,
    )
    return analysistest.end(env)

def _missing_variant_failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.expected_message)
    return analysistest.end(env)

_expected_apk_variant_test = analysistest.make(
    _expected_apk_variant_test_impl,
    attrs = {"expected_variant": attr.string(mandatory = True)},
)
_debug_app_test = analysistest.make(
    _debug_app_test_impl,
    attrs = {
        "excluded_argv_substrings": attr.string_list(),
        "expected_flavor": attr.string(),
        "expected_inputs": attr.string_list(),
    },
    config_settings = _DBG,
)
_profile_app_test = analysistest.make(
    _profile_app_test_impl,
    attrs = {"expected_flavor": attr.string()},
    config_settings = _ANDROID_PROFILE,
    extra_target_under_test_aspects = [aot_kernel_inspect_aspect],
)
_bootstrap_file_test = analysistest.make(_bootstrap_file_test_impl, config_settings = _DBG)
_missing_variant_failure_test = analysistest.make(
    _missing_variant_failure_test_impl,
    expect_failure = True,
    attrs = {"expected_message": attr.string(mandatory = True)},
)

def android_integration_profile_test_suite(name):
    """Defines unit and analysis tests for Android `flutter_integration_test` profile mode.

    Args:
        name: The `test_suite` target name.
    """
    unit_name = "%s_unit" % name
    small_unittest_suite(unit_name, _resolve_variant_unit_test)

    cases = [
        ("default", dict()),
        ("profile_only", dict(profile = True)),
        ("profile_and_variant", dict(profile = True, android_variant = "profile")),
        ("variant_only", dict(android_variant = "profile")),
        ("flavored_debug", dict(android_variant = "devDebug", flavor = "dev")),
        ("flavored_profile", dict(profile = True, android_variant = "devDebug", flavor = "dev")),
        ("flavored_profile_explicit", dict(profile = True, android_variant = "devProfile", flavor = "dev")),
        ("custom_variant_profile", dict(profile = True, android_variant = "stagingDebug")),
    ]
    for suffix, extra in cases:
        flutter_integration_test(
            name = "_it_prof_" + suffix,
            package_name = _PACKAGE,
            srcs = [_MAIN],
            main = _MAIN,
            platform = "android",
            android_app = stub_android_app,
            deps = _DEPS,
            tags = ["manual"],
            **extra
        )

    # Explicit `main` without listing `main` in `srcs` (plus extra helper source).
    flutter_integration_test(
        name = "_it_prof_main_only",
        package_name = _PACKAGE,
        main = _MAIN,
        platform = "android",
        android_app = stub_android_app,
        deps = _DEPS,
        tags = ["manual"],
    )
    flutter_integration_test(
        name = "_it_prof_main_with_helper_src",
        package_name = _PACKAGE,
        main = _MAIN,
        srcs = [_HELPER_SRC],
        platform = "android",
        android_app = stub_android_app,
        deps = _DEPS,
        tags = ["manual"],
    )

    flutter_library(
        name = "_it_prof_owned_app_lib",
        package_name = _PACKAGE,
        srcs = [_HELPER_SRC],
        tags = ["manual"],
        deps = _DEPS,
    )
    flutter_integration_test(
        name = "_it_prof_owned_app_src",
        package_name = _PACKAGE,
        main = _MAIN,
        app_srcs = [_HELPER_SRC],
        platform = "android",
        android_app = stub_android_app,
        deps = _DEPS + [":_it_prof_owned_app_lib"],
        tags = ["manual"],
    )

    flutter_integration_test(
        name = "_it_prof_missing_profile",
        package_name = _PACKAGE,
        srcs = [_MAIN],
        main = _MAIN,
        platform = "android",
        android_app = _debug_only_pin_app,
        profile = True,
        deps = _DEPS,
        tags = ["manual"],
    )

    flutter_integration_test(
        name = "_it_prof_missing_flavored_profile",
        package_name = _PACKAGE,
        srcs = [_MAIN],
        main = _MAIN,
        platform = "android",
        android_app = _flavored_debug_only_pin_app,
        android_variant = "devDebug",
        profile = True,
        deps = _DEPS,
        tags = ["manual"],
    )

    tests = [":" + unit_name]
    expected_variants = [
        ("default", "debug"),
        ("profile_only", "profile"),
        ("profile_and_variant", "profile"),
        ("variant_only", "profile"),
        ("flavored_debug", "devDebug"),
        ("flavored_profile", "devProfile"),
        ("flavored_profile_explicit", "devProfile"),
        ("custom_variant_profile", "stagingProfile"),
    ]
    for suffix, expected_variant in expected_variants:
        t_name = "%s_%s_variant_test" % (name, suffix)
        _expected_apk_variant_test(
            name = t_name,
            size = "small",
            target_under_test = ":___it_prof_%s_android_apk" % suffix,
            expected_variant = expected_variant,
        )
        tests.append(":" + t_name)

    _debug_app_test(
        name = "%s_default_app_test" % name,
        size = "small",
        target_compatible_with = HOST_COMPATIBLE,
        target_under_test = ":___it_prof_default_app",
        expected_inputs = [_MAIN],
    )
    tests.append(":%s_default_app_test" % name)

    _debug_app_test(
        name = "%s_flavored_debug_app_test" % name,
        size = "small",
        target_compatible_with = HOST_COMPATIBLE,
        target_under_test = ":___it_prof_flavored_debug_app",
        expected_flavor = "dev",
        expected_inputs = [_MAIN],
    )
    tests.append(":%s_flavored_debug_app_test" % name)

    _debug_app_test(
        name = "%s_main_only_app_test" % name,
        size = "small",
        target_compatible_with = HOST_COMPATIBLE,
        target_under_test = ":___it_prof_main_only_app",
        expected_inputs = [_MAIN],
    )
    tests.append(":%s_main_only_app_test" % name)

    _debug_app_test(
        name = "%s_main_with_helper_src_app_test" % name,
        size = "small",
        target_compatible_with = HOST_COMPATIBLE,
        target_under_test = ":___it_prof_main_with_helper_src_app",
        expected_inputs = [_MAIN, _HELPER_SRC],
    )
    tests.append(":%s_main_with_helper_src_app_test" % name)

    _debug_app_test(
        name = "%s_owned_app_src_app_test" % name,
        size = "small",
        target_compatible_with = HOST_COMPATIBLE,
        target_under_test = ":___it_prof_owned_app_src_app",
        expected_inputs = [_MAIN],
        excluded_argv_substrings = [_HELPER_SRC],
    )
    tests.append(":%s_owned_app_src_app_test" % name)

    _bootstrap_file_test(
        name = "%s_main_only_bootstrap_test" % name,
        size = "small",
        target_under_test = ":___it_prof_main_only_bootstrap",
    )
    tests.append(":%s_main_only_bootstrap_test" % name)

    for suffix, flavor in [
        ("profile_only", ""),
        ("profile_and_variant", ""),
        ("variant_only", ""),
        ("flavored_profile", "dev"),
        ("flavored_profile_explicit", "dev"),
    ]:
        app_test_name = "%s_%s_app_test" % (name, suffix)
        _profile_app_test(
            name = app_test_name,
            size = "small",
            target_compatible_with = HOST_COMPATIBLE,
            target_under_test = ":___it_prof_%s_app" % suffix,
            expected_flavor = flavor,
        )
        tests.append(":" + app_test_name)

    _missing_variant_failure_test(
        name = "%s_missing_profile_variant_test" % name,
        size = "small",
        target_under_test = ":___it_prof_missing_profile_android_apk",
        expected_message = "has no variant `profile` of the app (it has debug)",
    )
    tests.append(":%s_missing_profile_variant_test" % name)

    _missing_variant_failure_test(
        name = "%s_missing_flavored_profile_variant_test" % name,
        size = "small",
        target_under_test = ":___it_prof_missing_flavored_profile_android_apk",
        expected_message = "has no variant `devProfile` of the app (it has devDebug)",
    )
    tests.append(":%s_missing_flavored_profile_variant_test" % name)

    native.test_suite(name = name, tests = tests)
