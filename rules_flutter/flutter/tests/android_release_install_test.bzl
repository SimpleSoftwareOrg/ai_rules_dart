"""Starlark unit and analysis tests for `<name>_install` on release and profile variants (#556)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@rules_java//java:defs.bzl", "java_library")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR", "BuildModeInfo")
load("//flutter/private/android_model:targets.bzl", "android_model_app")

visibility(["//flutter/tests/..."])

def _stub_exe_impl(ctx):
    exe = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(exe, "", is_executable = True)
    return [DefaultInfo(executable = exe)]

_stub_exe = rule(implementation = _stub_exe_impl, executable = True, doc = "Executable stub for hub tools.")

def _stub_file_impl(ctx):
    f = ctx.actions.declare_file(ctx.attr.out_name or ctx.label.name)
    ctx.actions.write(f, ctx.attr.content)
    return [DefaultInfo(files = depset([f]))]

_stub_file = rule(
    implementation = _stub_file_impl,
    attrs = {
        "content": attr.string(default = ""),
        "out_name": attr.string(default = ""),
    },
    doc = "Static file stub.",
)

def _stub_app_impl(ctx):
    assets = ctx.actions.declare_directory(ctx.label.name + "_assets")
    ctx.actions.run_shell(outputs = [assets], command = "mkdir -p " + assets.path, toolchain = None)
    icu = ctx.actions.declare_file(ctx.label.name + "_icudtl.dat")
    ctx.actions.write(icu, "")
    mode = ctx.attr._build_mode[BuildModeInfo].mode
    code = ctx.actions.declare_file(ctx.label.name + (".dill" if mode == "debug" else "_libapp.so"))
    ctx.actions.write(code, "")
    return [
        FlutterApplicationInfo(
            mode = mode,
            flavor = "",
            aot_output = None if mode == "debug" else code,
            aot_strip = False,
            kernel_dill = code if mode == "debug" else None,
            flutter_assets = assets,
            icu_data = icu,
            native_libs = [],
            bundled_code_assets = struct(libraries = [], directory = None),
            plugins = [],
        ),
    ]

_stub_app = rule(
    implementation = _stub_app_impl,
    attrs = BUILD_MODE_ATTR,
    doc = "Minimal FlutterApplicationInfo stub, in the mode its variant asks for.",
)

def _variant(name, build_type, debuggable, signing_name):
    return {
        "application_id": "dev.test.releaseinstall",
        "namespace": "dev.test.releaseinstall",
        "build_type": build_type,
        "debuggable": debuggable,
        "minify": False,
        "shrink_resources": False,
        "min_sdk": 24,
        "target_sdk": 36,
        "flavors": [],
        "manifest_placeholders": {},
        "build_config_fields": {},
        "ndk_abi_filters": ["arm64-v8a", "armeabi-v7a"],
        "signing": {
            "name": signing_name,
            "v1": False,
            "v2": True,
            "v3": True,
        },
        "packaging": {
            "excludes": [],
            "pick_firsts": [],
            "merges": [],
            "jni_excludes": [],
            "jni_pick_firsts": [],
        },
        "res_values": {},
        "sources": {
            "aidl": [],
            "assets": [],
            "baseline_profiles": [],
            "java": [],
            "java_resources": [],
            "jni_libs": [],
            "kotlin": [],
            "manifests": ["app:" + name + "_stub_manifest.xml"],
            "res": [],
            "shaders": [],
        },
        "compile": "cp_empty",
        "runtime": "cp_empty",
        "proguard_files": [],
    }

def _model(name):
    return {
        "tools": {"agp": "9.1.1"},
        "tool_classpaths": {
            "r8": ["stub"],
            "manifest_merger": ["stub"],
            "apksig": ["stub"],
            "r_class_writer": ["stub"],
            "resource_compiler": ["stub"],
            "aapt2_linux": ["stub"],
            "aapt2_osx": ["stub"],
            "aapt2_windows": ["stub"],
        },
        "artifacts": {},
        "classpaths": {"cp_empty": []},
        "inputs": {},
        "projects": {
            ":app": {
                "type": "application",
                "dir": "app:android/app",
                "compile_sdk": "android-36",
                "gradle_plugins": ["com.android.build.gradle.AppPlugin"],
                "build_features": {"buildConfig": True},
                "build_types": [
                    {"name": "debug", "crunch_pngs": False},
                    {"name": "profile", "crunch_pngs": False},
                    {"name": "release", "crunch_pngs": False},
                ],
                "variants": {
                    "debug": _variant(name, "debug", True, "debug"),
                    "profile": _variant(name, "profile", False, "debug"),
                    "release": _variant(name, "release", False, "release"),
                },
            },
        },
    }

_INFO = {
    "app_dir": "",
    "exe": "",
    "host_os": "linux",
    "lambda_stubs": [],
    "model_label": "//:android_model.json",
    "ndk_host": "linux-x86_64",
    "pin_command": "bazel run //:android_pin",
    "pubspec_version": "1.0.0+1",
}

def _targets_check_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, [], ctx.attr.problems)
    return unittest.end(env)

_targets_check_test = unittest.make(
    _targets_check_impl,
    attrs = {"problems": attr.string_list()},
)

def _install_target_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(
        env,
        target[DefaultInfo].files_to_run.executable != None,
        "%s must be executable" % target.label,
    )
    runfiles = [f.basename for f in target[DefaultInfo].default_runfiles.files.to_list()]
    for needle in ctx.attr.expect_runfiles:
        matched = [r for r in runfiles if needle in r]
        asserts.true(env, bool(matched), "expected %r in runfiles %s" % (needle, runfiles))
    for unexpected in ctx.attr.forbid_runfiles:
        matched = [r for r in runfiles if unexpected in r]
        asserts.false(env, bool(matched), "unexpected %r in runfiles %s" % (unexpected, runfiles))
    return analysistest.end(env)

_install_target_test = analysistest.make(
    _install_target_test_impl,
    attrs = {
        "expect_runfiles": attr.string_list(),
        "forbid_runfiles": attr.string_list(),
    },
    config_settings = {
        "//command_line_option:tool_java_language_version": "11",
        "//command_line_option:tool_java_runtime_version": "remotejdk_11",
    },
)

def _install_args_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    asserts.equals(env, 1, len(actions))
    if not actions:
        return analysistest.end(env)
    content = actions[0].content
    for needle in ctx.attr.expect_lines:
        asserts.true(env, needle in content, "expected %r in install args:\n%s" % (needle, content))
    for forbidden in ctx.attr.forbid_lines:
        asserts.false(env, forbidden in content, "unexpected %r in install args:\n%s" % (forbidden, content))
    return analysistest.end(env)

_install_args_test = analysistest.make(
    _install_args_test_impl,
    attrs = {
        "expect_lines": attr.string_list(),
        "forbid_lines": attr.string_list(),
    },
)

def android_release_install_test_suite(name):
    """Declares Starlark unit and analysis tests for release/profile `<name>_install` (#556).

    Args:
        name: Name prefix for the generated test targets and suite.
    """
    hub_prefix = name + "_hub_"
    for suffix in ("tool", "aapt2", "llvm_strip", "llvm_objcopy"):
        _stub_exe(name = hub_prefix + suffix, tags = ["manual"])
    java_library(name = hub_prefix + "tool_lib", tags = ["manual"])
    java_library(name = hub_prefix + "ext_r", tags = ["manual"])
    java_library(name = hub_prefix + "android_jar_android-36", tags = ["manual"])
    _stub_file(name = hub_prefix + "boot_android-36", out_name = hub_prefix + "boot_android-36.jar", tags = ["manual"])
    _stub_file(name = hub_prefix + "sdk/platforms/android-36/android.jar", tags = ["manual"])
    native.filegroup(name = hub_prefix + "pin_inputs", srcs = [], tags = ["manual"])
    native.filegroup(name = hub_prefix + "pin_optional_inputs", srcs = [], tags = ["manual"])
    native.filegroup(name = hub_prefix + "pin_workspace_inputs", srcs = [], tags = ["manual"])

    _stub_file(name = name + "_stub_manifest", out_name = name + "_stub_manifest.xml", content = "<manifest/>", tags = ["manual"])
    _stub_app(name = name + "_dart_app", tags = ["manual"])

    model = _model(name)
    hub = ":" + hub_prefix

    rel_name = name + "_rel"
    android_model_app(
        name = rel_name,
        model = model,
        info = _INFO,
        hub = hub,
        application = ":" + name + "_dart_app",
        variant = "release",
        split_per_abi = True,
        abis = ["arm64-v8a", "armeabi-v7a"],
        tags = ["manual"],
    )

    prof_name = name + "_prof"
    android_model_app(
        name = prof_name,
        model = model,
        info = _INFO,
        hub = hub,
        application = ":" + name + "_dart_app",
        variant = "profile",
        tags = ["manual"],
    )

    dbg_name = name + "_dbg"
    android_model_app(
        name = dbg_name,
        model = model,
        info = _INFO,
        hub = hub,
        application = ":" + name + "_dart_app",
        variant = "debug",
        tags = ["manual"],
    )

    dbg_ext_name = name + "_dbg_ext"
    android_model_app(
        name = dbg_ext_name,
        model = model,
        info = _INFO,
        hub = hub,
        application = ":" + name + "_dart_app",
        variant = "debug",
        signing = "external",
        tags = ["manual"],
    )

    problems = []
    for target in (
        rel_name + "_install",
        rel_name + "_sign",
        rel_name + "_bundle_sign",
        prof_name + "_install",
        dbg_name + "_install",
        dbg_ext_name + "_install",
        dbg_ext_name + "_sign",
        dbg_ext_name + "_bundle_sign",
    ):
        if not native.existing_rule(target):
            problems.append("expected %s to exist" % target)
    if native.existing_rule(prof_name + "_sign"):
        problems.append("unexpected %s for debug-signed profile build" % (prof_name + "_sign"))
    if native.existing_rule(dbg_name + "_install_args"):
        problems.append("unexpected %s for debug build" % (dbg_name + "_install_args"))
    for helper in (rel_name + "_install_raw", rel_name + "_install_args", prof_name + "_install_raw", prof_name + "_install_args", dbg_ext_name + "_install_raw", dbg_ext_name + "_install_args"):
        rule = native.existing_rule(helper)
        if not rule:
            problems.append("expected helper %s" % helper)
        else:
            if "manual" not in rule.get("tags", ()):
                problems.append("helper %s missing manual tag" % helper)
            if rule.get("visibility") != ("//visibility:private",):
                problems.append("helper %s not private: %r" % (helper, rule.get("visibility")))
    dbg_ext_raw = native.existing_rule(dbg_ext_name + "_install_raw")
    if dbg_ext_raw and dbg_ext_raw.get("main_class") != "rules_flutter.android.ReleaseInstall":
        problems.append("expected %s to run ReleaseInstall, got %r" % (dbg_ext_name + "_install_raw", dbg_ext_raw.get("main_class")))
    dbg_raw = native.existing_rule(dbg_name + "_install_raw")
    if dbg_raw and dbg_raw.get("main_class") != "rules_flutter.android.Install":
        problems.append("expected %s to run Install, got %r" % (dbg_name + "_install_raw", dbg_raw.get("main_class")))

    tests = []
    _targets_check_test(name = name + "_targets_check", problems = problems, size = "small")
    tests.append(":" + name + "_targets_check")

    _install_target_test(
        name = name + "_rel_install_target_test",
        target_under_test = ":" + rel_name + "_install",
        expect_runfiles = [
            rel_name + "_apk-unsigned.apk",
            rel_name + "_apk_arm64_v8a-unsigned.apk",
            rel_name + "_apk_armeabi_v7a-unsigned.apk",
            rel_name + "_bundle-unsigned.aab",
            rel_name + "_install_args.sign_args",
            "debug.keystore",
        ],
        size = "small",
    )
    tests.append(":" + name + "_rel_install_target_test")

    _install_args_test(
        name = name + "_rel_install_args_test",
        target_under_test = ":" + rel_name + "_install_args",
        expect_lines = [
            "--package\ndev.test.releaseinstall",
            "--needs-sign",
            "--abi-apk\narm64-v8a=",
            "--abi-apk\narmeabi-v7a=",
            "--bundle\n",
            "--debug-keystore\n",
            "--v1\nfalse",
            "--v2\ntrue",
            "--v3\ntrue",
        ],
        size = "small",
    )
    tests.append(":" + name + "_rel_install_args_test")

    _install_args_test(
        name = name + "_prof_install_args_test",
        target_under_test = ":" + prof_name + "_install_args",
        expect_lines = [
            "--package\ndev.test.releaseinstall",
            "--bundle\n",
            "--debug-keystore\n",
        ],
        forbid_lines = ["--needs-sign"],
        size = "small",
    )
    tests.append(":" + name + "_prof_install_args_test")

    _install_target_test(
        name = name + "_dbg_install_target_test",
        target_under_test = ":" + dbg_name + "_install",
        expect_runfiles = [dbg_name + "_base.apk"],
        forbid_runfiles = [dbg_name + "_bundle", "_install_args.sign_args"],
        size = "small",
    )
    tests.append(":" + name + "_dbg_install_target_test")

    _install_target_test(
        name = name + "_dbg_ext_install_target_test",
        target_under_test = ":" + dbg_ext_name + "_install",
        expect_runfiles = [
            dbg_ext_name + "_apk-unsigned.apk",
            dbg_ext_name + "_bundle-unsigned.aab",
            dbg_ext_name + "_install_args.sign_args",
            "debug.keystore",
        ],
        forbid_runfiles = [dbg_ext_name + "_base.apk"],
        size = "small",
    )
    tests.append(":" + name + "_dbg_ext_install_target_test")

    _install_args_test(
        name = name + "_dbg_ext_install_args_test",
        target_under_test = ":" + dbg_ext_name + "_install_args",
        expect_lines = [
            "--package\ndev.test.releaseinstall",
            "--config\nrelease",
            "--needs-sign",
            "--split\nbase=",
            "--bundle\n",
            "--debug-keystore\n",
        ],
        forbid_lines = [
            "--config\ndebug",
            "--v1",
            "--v2",
            "--v3",
        ],
        size = "small",
    )
    tests.append(":" + name + "_dbg_ext_install_args_test")

    native.test_suite(name = name, tests = tests)
