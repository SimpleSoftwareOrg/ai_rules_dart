"""Analysis tests for AGP 9.3+ global synthetics dex generation and packaging."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_java//java:defs.bzl", "java_import")
load("//flutter/private/android_model:targets.bzl", "android_model_app")

visibility(["//flutter/tests/..."])

def _stub_exec_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(out, "", is_executable = True)
    return [DefaultInfo(executable = out, files = depset([out]))]

_stub_exec = rule(
    implementation = _stub_exec_impl,
    executable = True,
)

def _dex_args(argv):
    """Values passed to `--dex` flags in `argv`, in order."""
    out = []
    for i in range(len(argv) - 1):
        if argv[i] == "--dex":
            out.append(argv[i + 1])
    return out

def _global_synthetics_action_test_impl(ctx):
    """`RdfGlobalSynthetics` runs with android.jar + minSdk and declares `<app>_global_synthetics.dex`."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    asserts.equals(env, ["RdfGlobalSynthetics"], [a.mnemonic for a in actions])
    action = actions[0]
    inputs = [f.path for f in action.inputs.to_list()]
    asserts.true(env, [p for p in inputs if p.endswith("android.jar")], "android.jar input in %s" % inputs)
    asserts.equals(env, 1, len(action.outputs.to_list()))
    out = action.outputs.to_list()[0]
    asserts.true(env, out.basename.endswith("_global_synthetics.dex"), "output basename %s" % out.basename)
    asserts.true(env, "globals-dex" in action.argv, "globals-dex command in %s" % action.argv)
    asserts.true(env, "--min-api" in action.argv and "24" in action.argv, "--min-api 24 in %s" % action.argv)
    return analysistest.end(env)

def _apk_global_synthetics_test_impl(ctx):
    """Checks whether `<app>_global_synthetics.dex` is packaged last in `RdfApk` or `RdfBundle`."""
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == ctx.attr.mnemonic]
    asserts.equals(env, 1, len(actions), "expected one %s action" % ctx.attr.mnemonic)
    action = actions[0]
    dex_args = _dex_args(action.argv)
    inputs = [f.basename for f in action.inputs.to_list()]
    has_gs = [d for d in dex_args if d.endswith("_global_synthetics.dex")]
    if ctx.attr.expect_present:
        asserts.equals(env, 1, len(has_gs), "expected one global synthetics dex in %s" % dex_args)
        asserts.true(
            env,
            dex_args and dex_args[-1].endswith("_global_synthetics.dex"),
            "global synthetics dex must be last in %s" % dex_args,
        )
        asserts.true(
            env,
            [i for i in inputs if i.endswith("_global_synthetics.dex")],
            "global synthetics dex in inputs %s" % inputs,
        )
    else:
        asserts.equals(env, [], has_gs, "unexpected global synthetics dex in %s" % dex_args)
        asserts.equals(
            env,
            [],
            [i for i in inputs if i.endswith("_global_synthetics.dex")],
            "unexpected global synthetics dex in inputs %s" % inputs,
        )
    return analysistest.end(env)

def _dex_merge_globals_test_impl(ctx):
    """Checks whether `RdfDexMerge` receives per-library `.globals` inputs."""
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "RdfDexMerge"]
    asserts.equals(env, 1, len(actions), "expected one RdfDexMerge action")
    action = actions[0]
    inputs = [f.basename for f in action.inputs.to_list()]
    globals_inputs = [i for i in inputs if i.endswith(".globals")]
    globals_flags = [a for a in action.argv if a == "--globals"]
    if ctx.attr.expect_globals:
        asserts.true(env, len(globals_inputs) > 0, "expected .globals in inputs %s" % inputs)
        asserts.true(env, len(globals_flags) > 0, "expected --globals in argv %s" % action.argv)
    else:
        asserts.equals(env, [], globals_inputs, "unexpected .globals in inputs %s" % inputs)
        asserts.equals(env, [], globals_flags, "unexpected --globals in argv %s" % action.argv)
    return analysistest.end(env)

_global_synthetics_action_test = analysistest.make(_global_synthetics_action_test_impl)
_apk_global_synthetics_test = analysistest.make(
    _apk_global_synthetics_test_impl,
    attrs = {
        "expect_present": attr.bool(mandatory = True),
        "mnemonic": attr.string(default = "RdfApk"),
    },
)
_dex_merge_globals_test = analysistest.make(
    _dex_merge_globals_test_impl,
    attrs = {"expect_globals": attr.bool(mandatory = True)},
)

def _variant(build_type, debuggable, minify):
    return {
        "application_id": "com.example.gs",
        "build_config_fields": {},
        "build_type": build_type,
        "bundle": {},
        "compile": "empty",
        "debuggable": debuggable,
        "flavors": [],
        "manifest_placeholders": {},
        "min_sdk": 24,
        "minify": minify,
        "namespace": "com.example.gs",
        "ndk_abi_filters": ["arm64-v8a"],
        "packaging": {
            "dex_use_legacy": False,
            "excludes": [],
            "jni_excludes": [],
            "jni_pick_firsts": [],
            "merges": [],
            "pick_firsts": [],
        },
        "proguard_files": ["text:default"] if minify else [],
        "res_values": {},
        "runtime": "empty",
        "sources": {
            "assets": [],
            "jni_libs": [],
            "kotlin": [],
            "java": [],
            "manifests": ["app:_gs_AndroidManifest.xml"],
            "res": [],
        },
        "target_sdk": 36,
    }

def _model(agp):
    return {
        "artifacts": {},
        "classpaths": {"empty": []},
        "generated_sources": {},
        "inputs": {},
        "proguard_texts": {"default": "-keep class * { *; }"},
        "projects": {
            ":app": {
                "build_features": {"buildConfig": True},
                "build_types": [
                    {"crunch_pngs": False, "name": "debug"},
                    {"crunch_pngs": False, "name": "profile"},
                    {"crunch_pngs": False, "name": "release"},
                    {"crunch_pngs": False, "name": "unminifiedRelease"},
                ],
                "build_tools": "36.0.0",
                "compile_sdk": "android-36",
                "dir": "app:",
                "gradle_plugins": [],
                "ndk_version": "28.2.13676358",
                "type": "application",
                "variants": {
                    "debug": _variant("debug", True, False),
                    "profile": _variant("profile", True, False),
                    "release": _variant("release", False, True),
                    "unminifiedRelease": _variant("release", False, False),
                },
            },
        },
        "tool_classpaths": {
            "aapt2_linux": ["x"],
            "aapt2_osx": ["x"],
            "aapt2_windows": ["x"],
            "apksig": ["x"],
            "manifest_merger": ["x"],
            "r8": ["x"],
            "r_class_writer": ["x"],
            "resource_compiler": ["x"],
        },
        "tools": {"agp": agp},
    }

_INFO = {
    "app_dir": "flutter/tests",
    "exe": "",
    "host_os": "linux",
    "model_label": "//flutter/tests:android_model.json",
    "ndk_host": "linux-x86_64",
    "pin_command": "bazel run //:android_pin",
}

def _declare_hub_stubs():
    write_file(
        name = "_gs_manifest_stub",
        out = "_gs_AndroidManifest.xml",
        content = ['<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="com.example.gs"/>', ""],
    )
    write_file(
        name = "_gs_sdk/platforms/android-36/android.jar",
        out = "_gs_android.jar",
        content = [""],
    )
    write_file(
        name = "_gs_ext_r_jar",
        out = "_gs_ext_r.jar",
        content = [""],
    )
    java_import(
        name = "_gs_android_jar_android-36",
        jars = [":_gs_sdk/platforms/android-36/android.jar"],
        neverlink = True,
        tags = ["manual"],
    )
    java_import(
        name = "_gs_ext_r",
        jars = [":_gs_ext_r_jar"],
        neverlink = True,
        tags = ["manual"],
    )
    java_import(
        name = "_gs_tool_lib",
        jars = [":_gs_ext_r_jar"],
        tags = ["manual"],
    )
    native.filegroup(
        name = "_gs_boot_android-36",
        srcs = [":_gs_sdk/platforms/android-36/android.jar"],
        tags = ["manual"],
    )
    native.filegroup(
        name = "_gs_pin_inputs",
        srcs = [],
        tags = ["manual"],
    )
    for tool_name in ("_gs_tool", "_gs_tool_once", "_gs_aapt2", "_gs_llvm_strip"):
        _stub_exec(name = tool_name, tags = ["manual"])

def android_global_synthetics_test_suite(name):
    """Declares Starlark analysis tests for AGP 9.3+ global synthetics dex actions.

    Args:
      name: The test_suite target name.
    """
    _declare_hub_stubs()
    hub = ":_gs_"
    model_93 = _model("9.3.1")
    model_93_alpha = _model("9.3.0-alpha01")
    model_91 = _model("9.1.1")
    model_8 = _model("8.11.1")

    android_model_app(name = "_gs_app_93_debug", model = model_93, info = _INFO, hub = hub, variant = "debug", tags = ["manual"])
    android_model_app(name = "_gs_app_93_profile", model = model_93, info = _INFO, hub = hub, variant = "profile", tags = ["manual"])
    android_model_app(name = "_gs_app_93_alpha_debug", model = model_93_alpha, info = _INFO, hub = hub, variant = "debug", tags = ["manual"])
    android_model_app(name = "_gs_app_93_release", model = model_93, info = _INFO, hub = hub, variant = "release", tags = ["manual"])
    android_model_app(name = "_gs_app_93_unmin_release", model = model_93, info = _INFO, hub = hub, variant = "unminifiedRelease", tags = ["manual"])
    android_model_app(name = "_gs_app_91_debug", model = model_91, info = _INFO, hub = hub, variant = "debug", tags = ["manual"])
    android_model_app(name = "_gs_app_91_profile", model = model_91, info = _INFO, hub = hub, variant = "profile", tags = ["manual"])
    android_model_app(name = "_gs_app_8_debug", model = model_8, info = _INFO, hub = hub, variant = "debug", tags = ["manual"])

    tests = []
    _global_synthetics_action_test(
        name = name + "_action_93_debug",
        size = "small",
        target_under_test = ":_gs_app_93_debug_global_synthetics",
    )
    _global_synthetics_action_test(
        name = name + "_action_93_profile",
        size = "small",
        target_under_test = ":_gs_app_93_profile_global_synthetics",
    )
    tests += [":" + name + "_action_93_debug", ":" + name + "_action_93_profile"]

    apk_cases = [
        ("93_debug_apk", ":_gs_app_93_debug_apk", "RdfApk", True),
        ("93_debug_base", ":_gs_app_93_debug_base", "RdfApk", True),
        ("93_profile_apk", ":_gs_app_93_profile_apk", "RdfApk", True),
        ("93_profile_bundle", ":_gs_app_93_profile_bundle", "RdfBundle", True),
        ("93_alpha_debug_apk", ":_gs_app_93_alpha_debug_apk", "RdfApk", True),
        ("93_release_apk", ":_gs_app_93_release_apk", "RdfApk", False),
        ("93_unmin_release_apk", ":_gs_app_93_unmin_release_apk", "RdfApk", False),
        ("91_debug_apk", ":_gs_app_91_debug_apk", "RdfApk", False),
        ("91_debug_base", ":_gs_app_91_debug_base", "RdfApk", False),
        ("91_profile_apk", ":_gs_app_91_profile_apk", "RdfApk", False),
        ("8_debug_apk", ":_gs_app_8_debug_apk", "RdfApk", False),
    ]
    for suffix, target, mnemonic, expected in apk_cases:
        _apk_global_synthetics_test(
            name = name + "_" + suffix,
            size = "small",
            target_under_test = target,
            mnemonic = mnemonic,
            expect_present = expected,
        )
        tests.append(":" + name + "_" + suffix)

    merge_cases = [
        ("93_debug_merge_project", ":_gs_app_93_debug_dex_project", False),
        ("93_debug_merge_base", ":_gs_app_93_debug_dex_base", False),
        ("93_profile_merge_project", ":_gs_app_93_profile_dex_project", False),
        ("93_unmin_release_merge_project", ":_gs_app_93_unmin_release_dex_project", True),
        ("91_debug_merge_project", ":_gs_app_91_debug_dex_project", True),
        ("91_debug_merge_base", ":_gs_app_91_debug_dex_base", True),
        ("91_profile_merge_project", ":_gs_app_91_profile_dex_project", True),
        ("8_debug_merge_project", ":_gs_app_8_debug_dex_project", True),
    ]
    for suffix, target, expected in merge_cases:
        _dex_merge_globals_test(
            name = name + "_" + suffix,
            size = "small",
            target_under_test = target,
            expect_globals = expected,
        )
        tests.append(":" + name + "_" + suffix)

    native.test_suite(
        name = name,
        tests = tests,
    )
