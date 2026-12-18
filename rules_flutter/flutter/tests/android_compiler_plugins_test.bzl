"""Unit, analysis, and build/runtime tests for Android Kotlin serialization and parcelize compiler plugins."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_java//java:defs.bzl", "java_import", "java_library", "java_plugin", "java_test")
load("@rules_kotlin//kotlin:core.bzl", "kt_plugin_cfg")
load("@rules_kotlin//kotlin:jvm.bzl", "kt_jvm_library")
load(
    "//flutter/private/android_model:targets.bzl",
    "android_model_app",
    "android_model_compiler_plugins",
    "android_model_problems",
)

visibility(["//flutter/tests/..."])

def _stub_exec_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(out, "", is_executable = True)
    return [DefaultInfo(executable = out, files = depset([out]))]

_stub_exec = rule(
    implementation = _stub_exec_impl,
    executable = True,
)

def _model(plugin_jars = [], plugin_options = []):
    return {
        "artifacts": {},
        "classpaths": {"empty": []},
        "generated_sources": {},
        "inputs": {},
        "projects": {
            ":app": {
                "build_features": {},
                "build_tools": "36.0.0",
                "build_types": [{"crunch_pngs": False, "debuggable": True, "minify": False, "name": "debug", "shrink_resources": False}],
                "compile_sdk": "android-36",
                "dir": "app:android",
                "gradle_plugins": ["org.jetbrains.kotlin.gradle.plugin.KotlinAndroidPluginWrapper"],
                "java": {"core_library_desugaring": False, "source": "17", "target": "17"},
                "namespace": "dev.rdf.cp",
                "ndk_version": "28.2.13676358",
                "type": "application",
                "variants": {
                    "debug": {
                        "annotation_processor_args": {},
                        "application_id": "dev.rdf.cp",
                        "build_config_fields": {},
                        "build_type": "debug",
                        "compile": "empty",
                        "consumer_proguard_files": [],
                        "debuggable": True,
                        "flavors": [],
                        "javac_args": [],
                        "kotlin": {
                            "api_version": None,
                            "free_compiler_args": [],
                            "jvm_target": "17",
                            "language_version": None,
                            "module_name": "app_debug",
                            "opt_in": [],
                            "plugin_jars": plugin_jars,
                            "plugin_options": plugin_options,
                        },
                        "ksp_args": {},
                        "manifest_placeholders": {},
                        "min_sdk": 24,
                        "minify": False,
                        "namespace": "dev.rdf.cp",
                        "ndk_abi_filters": ["arm64-v8a"],
                        "packaging": {
                            "dex_use_legacy": False,
                            "excludes": [],
                            "jni_excludes": [],
                            "jni_pick_firsts": [],
                            "merges": [],
                            "pick_firsts": [],
                        },
                        "proguard_files": [],
                        "res_values": {},
                        "runtime": "empty",
                        "sources": {
                            "aidl": [],
                            "assets": [],
                            "baseline_profiles": [],
                            "java": [],
                            "java_resources": [],
                            "jni_libs": [],
                            "kotlin": ["app:fixtures/android_compiler_plugins/dev/rdf/test"],
                            "manifests": ["app:_cp_AndroidManifest.xml"],
                            "res": [],
                            "shaders": [],
                        },
                        "target_sdk": 36,
                    },
                },
            },
        },
        "proguard_texts": {},
        "pub_packages": {},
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
        "tools": {"agp": "9.1.1"},
    }

_INFO = {
    "app_dir": "flutter/tests",
    "exe": "",
    "host_os": "linux",
    "model_label": "//flutter/tests:android_model.json",
    "ndk_host": "linux-x86_64",
    "pin_command": "bazel run //:android_pin",
}

def _problems_for(plugin_jars = [], plugin_options = []):
    m = _model(plugin_jars = plugin_jars, plugin_options = plugin_options)
    p = m["projects"][":app"]
    v = p["variants"]["debug"]
    return android_model_problems(m, ":app", p, v)

def _problems_unit_test_impl(ctx):
    env = unittest.begin(ctx)

    # Serialization and parcelize compiler plugin jars are accepted across standard naming forms.
    for jar in (
        "kotlin-serialization-compiler-plugin-2.4.0.jar",
        "kotlin-serialization-compiler-plugin-embeddable-2.4.0.jar",
        "kotlinx-serialization-compiler-plugin-2.4.0.jar",
        "kotlin-parcelize-compiler-2.4.0.jar",
        "kotlin-parcelize-compiler-embeddable-2.4.0.jar",
    ):
        asserts.equals(env, [], _problems_for(plugin_jars = [jar]), "expected %s to be accepted" % jar)

    # Known handled jars (kapt/KSP/compiler/stdlib/annotations) remain accepted.
    asserts.equals(
        env,
        [],
        _problems_for(plugin_jars = [
            "annotations-13.0.jar",
            "kotlin-annotation-processing-gradle-2.4.10.jar",
            "kotlin-build-tools-api-2.4.20.jar",
            "kotlin-compiler-embeddable-2.4.20.jar",
            "kotlin-daemon-embeddable-2.4.20.jar",
            "kotlin-script-runtime-2.4.20.jar",
            "kotlin-stdlib-2.4.0.jar",
            "kotlinx-coroutines-core-jvm-1.8.0.jar",
            "kotlinx-serialization-core-jvm-1.9.0.jar",
            "symbol-processing-api-2.3.14.jar",
        ]),
    )

    # Unknown compiler plugins (including kotlinx-* plugins) are still refused.
    asserts.equals(
        env,
        ["project :app: Kotlin compiler plugin kotlin-allopen-compiler-plugin-2.4.0.jar"],
        _problems_for(plugin_jars = ["kotlin-allopen-compiler-plugin-2.4.0.jar"]),
    )
    asserts.equals(
        env,
        ["project :app: Kotlin compiler plugin kotlinx-atomicfu-compiler-plugin-0.25.0.jar"],
        _problems_for(plugin_jars = ["kotlinx-atomicfu-compiler-plugin-0.25.0.jar"]),
    )
    asserts.equals(
        env,
        ["project :app: Kotlin compiler plugin kotlinx-rpc-compiler-plugin-0.4.0.jar"],
        _problems_for(plugin_jars = ["kotlinx-rpc-compiler-plugin-0.4.0.jar"]),
    )

    # Known plugin options are accepted when their plugin is applied.
    asserts.equals(
        env,
        [],
        _problems_for(
            plugin_jars = ["kotlin-serialization-compiler-plugin-2.4.0.jar"],
            plugin_options = ["plugin:org.jetbrains.kotlinx.serialization:disableIntrinsic=true"],
        ),
    )
    asserts.equals(
        env,
        [],
        _problems_for(
            plugin_jars = ["kotlin-parcelize-compiler-2.4.0.jar"],
            plugin_options = [
                "plugin:org.jetbrains.kotlin.parcelize:experimentalCodeGeneration=true",
                "plugin:org.jetbrains.kotlin.parcelize:additionalAnnotation=dev.rdf.MyParcelize",
            ],
        ),
    )

    # Unknown or mismatched plugin options are refused instead of silently dropped.
    asserts.equals(
        env,
        ["project :app: Kotlin compiler plugin option plugin:org.jetbrains.kotlin.parcelize:unknownOpt=foo"],
        _problems_for(
            plugin_jars = ["kotlin-parcelize-compiler-2.4.0.jar"],
            plugin_options = ["plugin:org.jetbrains.kotlin.parcelize:unknownOpt=foo"],
        ),
    )
    asserts.equals(
        env,
        ["project :app: Kotlin compiler plugin option plugin:org.jetbrains.kotlinx.serialization:disableIntrinsic=maybe"],
        _problems_for(
            plugin_jars = ["kotlin-serialization-compiler-plugin-2.4.0.jar"],
            plugin_options = ["plugin:org.jetbrains.kotlinx.serialization:disableIntrinsic=maybe"],
        ),
    )
    asserts.equals(
        env,
        ["project :app: Kotlin compiler plugin option plugin:org.jetbrains.kotlin.allopen:annotation=dev.rdf.Open"],
        _problems_for(
            plugin_jars = [],
            plugin_options = ["plugin:org.jetbrains.kotlin.allopen:annotation=dev.rdf.Open"],
        ),
    )
    asserts.equals(
        env,
        ["project :app: Kotlin compiler plugin option plugin:org.jetbrains.kotlin.parcelize:experimentalCodeGeneration=true"],
        _problems_for(
            plugin_jars = [],
            plugin_options = ["plugin:org.jetbrains.kotlin.parcelize:experimentalCodeGeneration=true"],
        ),
    )
    asserts.equals(
        env,
        ["project :app: Kotlin compiler plugin option malformed-option"],
        _problems_for(
            plugin_jars = ["kotlin-parcelize-compiler-2.4.0.jar"],
            plugin_options = ["malformed-option"],
        ),
    )
    return unittest.end(env)

_problems_unit_test = unittest.make(_problems_unit_test_impl)

def _hub_plugin_rule_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, ctx.attr.expected_id, ctx.attr.actual_id)
    asserts.equals(env, ctx.attr.expected_visibility, ctx.attr.actual_visibility)
    asserts.equals(env, ctx.attr.expected_compile_phase, ctx.attr.actual_compile_phase)
    asserts.equals(env, ctx.attr.expected_stubs_phase, ctx.attr.actual_stubs_phase)
    asserts.equals(env, ctx.attr.expected_dep, ctx.attr.actual_dep)
    return unittest.end(env)

_hub_plugin_rule_test = unittest.make(
    _hub_plugin_rule_test_impl,
    attrs = {
        "actual_compile_phase": attr.bool(mandatory = True),
        "actual_dep": attr.string(mandatory = True),
        "actual_id": attr.string(mandatory = True),
        "actual_stubs_phase": attr.bool(mandatory = True),
        "actual_visibility": attr.string_list(mandatory = True),
        "expected_compile_phase": attr.bool(mandatory = True),
        "expected_dep": attr.string(mandatory = True),
        "expected_id": attr.string(mandatory = True),
        "expected_stubs_phase": attr.bool(mandatory = True),
        "expected_visibility": attr.string_list(mandatory = True),
    },
)

def _compiler_plugin_target_test_impl(ctx):
    env = analysistest.begin(ctx)
    files = [f.basename for f in analysistest.target_under_test(env)[DefaultInfo].files.to_list()]
    asserts.true(env, ctx.attr.expected_jar in files, "expected %s in %s" % (ctx.attr.expected_jar, files))
    return analysistest.end(env)

_compiler_plugin_target_test = analysistest.make(
    _compiler_plugin_target_test_impl,
    attrs = {"expected_jar": attr.string(mandatory = True)},
)

def _kt_compile_plugins_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "KotlinCompile"]
    asserts.equals(env, 1, len(actions), "expected one KotlinCompile action")
    action = actions[0]

    payload = ""
    for i in range(len(action.argv) - 1):
        if action.argv[i] == "--plugins_payload":
            payload = action.argv[i + 1]
    asserts.true(env, bool(payload), "expected --plugins_payload in argv")
    plugins = json.decode(payload).get("plugins", [])
    ids = [p["id"] for p in plugins]
    for plugin_id in ctx.attr.expected_ids:
        asserts.true(env, plugin_id in ids, "expected %s in plugin ids %s" % (plugin_id, ids))
    for plugin_id in ctx.attr.absent_ids:
        asserts.false(env, plugin_id in ids, "unexpected %s in plugin ids %s" % (plugin_id, ids))
    for p in plugins:
        if p["id"] in ctx.attr.expected_ids:
            asserts.equals(env, ["PLUGIN_PHASE_COMPILE", "PLUGIN_PHASE_STUBS"], p["phases"])
    for expected in ctx.attr.payload_contains:
        asserts.true(env, expected in payload, "expected %r in plugins_payload %r" % (expected, payload))
    return analysistest.end(env)

_kt_compile_plugins_test = analysistest.make(
    _kt_compile_plugins_test_impl,
    attrs = {
        "absent_ids": attr.string_list(default = []),
        "expected_ids": attr.string_list(default = []),
        "payload_contains": attr.string_list(default = []),
    },
)

def _refused_app_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.expected)
    return analysistest.end(env)

_refused_app_test = analysistest.make(
    _refused_app_test_impl,
    expect_failure = True,
    attrs = {"expected": attr.string(mandatory = True)},
)

def _declare_hub_stubs():
    write_file(
        name = "_cp_manifest_stub",
        out = "_cp_AndroidManifest.xml",
        content = ['<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="dev.rdf.cp"/>', ""],
    )
    write_file(
        name = "_cp_sdk/platforms/android-36/android.jar",
        out = "_cp_android.jar",
        content = [""],
    )
    write_file(
        name = "_cp_ext_r_jar",
        out = "_cp_ext_r.jar",
        content = [""],
    )
    java_import(
        name = "_cp_android_jar_android-36",
        jars = [":_cp_sdk/platforms/android-36/android.jar"],
        neverlink = True,
        tags = ["manual"],
    )
    java_import(
        name = "_cp_ext_r",
        jars = [":_cp_ext_r_jar"],
        neverlink = True,
        tags = ["manual"],
    )
    native.filegroup(
        name = "_cp_boot_android-36",
        srcs = [":_cp_sdk/platforms/android-36/android.jar"],
        tags = ["manual"],
    )
    native.filegroup(
        name = "_cp_pin_inputs",
        srcs = [],
        tags = ["manual"],
    )
    for tool_name in ("_cp_tool", "_cp_tool_once", "_cp_aapt2", "_cp_llvm_strip"):
        _stub_exec(name = tool_name, tags = ["manual"])
    android_model_compiler_plugins(prefix = "_cp_", tags = ["manual"])

def android_compiler_plugins_test_suite(name):
    """Declares unit, analysis, and build/runtime tests for Kotlin serialization and parcelize plugins.

    Args:
      name: The test_suite target name.
    """
    _declare_hub_stubs()
    hub = ":_cp_"

    set_rule = native.existing_rule("_cp_serialization_plugin")
    parc_rule = native.existing_rule("_cp_parcelize_plugin")

    tests = []
    _problems_unit_test(name = name + "_problems_unit_test", size = "small")
    tests.append(":" + name + "_problems_unit_test")

    _hub_plugin_rule_test(
        name = name + "_hub_serialization_rule_test",
        size = "small",
        actual_compile_phase = bool(set_rule["compile_phase"]),
        actual_dep = str(set_rule["deps"][0]),
        actual_id = set_rule["id"],
        actual_stubs_phase = bool(set_rule["stubs_phase"]),
        actual_visibility = list(set_rule["visibility"]),
        expected_compile_phase = True,
        expected_dep = str(Label("@rules_kotlin//kotlin/compiler:kotlinx-serialization-compiler-plugin")),
        expected_id = "org.jetbrains.kotlinx.serialization",
        expected_stubs_phase = True,
        expected_visibility = ["//visibility:public"],
    )
    tests.append(":" + name + "_hub_serialization_rule_test")

    _hub_plugin_rule_test(
        name = name + "_hub_parcelize_rule_test",
        size = "small",
        actual_compile_phase = bool(parc_rule["compile_phase"]),
        actual_dep = str(parc_rule["deps"][0]),
        actual_id = parc_rule["id"],
        actual_stubs_phase = bool(parc_rule["stubs_phase"]),
        actual_visibility = list(parc_rule["visibility"]),
        expected_compile_phase = True,
        expected_dep = str(Label("@rules_kotlin//kotlin/compiler:parcelize-compiler-plugin")),
        expected_id = "org.jetbrains.kotlin.parcelize",
        expected_stubs_phase = True,
        expected_visibility = ["//visibility:public"],
    )
    tests.append(":" + name + "_hub_parcelize_rule_test")

    _compiler_plugin_target_test(
        name = name + "_serialization_target_test",
        size = "small",
        expected_jar = "kotlinx-serialization-compiler-plugin.jar",
        target_under_test = ":_cp_serialization_plugin",
    )
    _compiler_plugin_target_test(
        name = name + "_parcelize_target_test",
        size = "small",
        expected_jar = "parcelize-compiler.jar",
        target_under_test = ":_cp_parcelize_plugin",
    )
    tests += [
        ":" + name + "_serialization_target_test",
        ":" + name + "_parcelize_target_test",
    ]

    # Wiring tests: plugins are wired ONLY into projects that apply them, with options if set.
    android_model_app(
        name = "_cp_app_plain",
        model = _model(),
        info = _INFO,
        hub = hub,
        variant = "debug",
        tags = ["manual"],
    )
    android_model_app(
        name = "_cp_app_set",
        model = _model(plugin_jars = ["kotlin-serialization-compiler-plugin-2.4.0.jar"]),
        info = _INFO,
        hub = hub,
        variant = "debug",
        tags = ["manual"],
    )
    android_model_app(
        name = "_cp_app_set_opts",
        model = _model(
            plugin_jars = ["kotlin-serialization-compiler-plugin-embeddable-2.4.0.jar"],
            plugin_options = ["plugin:org.jetbrains.kotlinx.serialization:disableIntrinsic=true"],
        ),
        info = _INFO,
        hub = hub,
        variant = "debug",
        tags = ["manual"],
    )
    android_model_app(
        name = "_cp_app_parc_opts",
        model = _model(
            plugin_jars = ["kotlin-parcelize-compiler-2.4.0.jar"],
            plugin_options = [
                "plugin:org.jetbrains.kotlin.parcelize:experimentalCodeGeneration=true",
                "plugin:org.jetbrains.kotlin.parcelize:additionalAnnotation=dev.rdf.MyParcelize",
            ],
        ),
        info = _INFO,
        hub = hub,
        variant = "debug",
        tags = ["manual"],
    )
    android_model_app(
        name = "_cp_app_bad_plugin",
        model = _model(plugin_jars = ["kotlin-allopen-compiler-plugin-2.4.0.jar"]),
        info = _INFO,
        hub = hub,
        variant = "debug",
        tags = ["manual"],
    )
    android_model_app(
        name = "_cp_app_bad_kotlinx_plugin",
        model = _model(plugin_jars = ["kotlinx-atomicfu-compiler-plugin-0.25.0.jar"]),
        info = _INFO,
        hub = hub,
        variant = "debug",
        tags = ["manual"],
    )
    android_model_app(
        name = "_cp_app_bad_option",
        model = _model(
            plugin_jars = ["kotlin-parcelize-compiler-2.4.0.jar"],
            plugin_options = ["plugin:org.jetbrains.kotlin.parcelize:unknownOpt=foo"],
        ),
        info = _INFO,
        hub = hub,
        variant = "debug",
        tags = ["manual"],
    )
    android_model_app(
        name = "_cp_app_orphan_option",
        model = _model(
            plugin_jars = [],
            plugin_options = ["plugin:org.jetbrains.kotlin.parcelize:experimentalCodeGeneration=true"],
        ),
        info = _INFO,
        hub = hub,
        variant = "debug",
        tags = ["manual"],
    )

    _kt_compile_plugins_test(
        name = name + "_plain_not_wired_test",
        size = "small",
        absent_ids = ["org.jetbrains.kotlinx.serialization", "org.jetbrains.kotlin.parcelize"],
        target_under_test = ":_cp_app_plain_project",
    )
    _kt_compile_plugins_test(
        name = name + "_set_wired_test",
        size = "small",
        absent_ids = ["org.jetbrains.kotlin.parcelize"],
        expected_ids = ["org.jetbrains.kotlinx.serialization"],
        payload_contains = ["kotlinx-serialization-compiler-plugin.jar"],
        target_under_test = ":_cp_app_set_project",
    )
    _kt_compile_plugins_test(
        name = name + "_set_opts_wired_test",
        size = "small",
        absent_ids = ["org.jetbrains.kotlin.parcelize"],
        expected_ids = ["org.jetbrains.kotlinx.serialization"],
        payload_contains = [
            "kotlinx-serialization-compiler-plugin.jar",
            '"key":"disableIntrinsic"',
            '"value":"true"',
        ],
        target_under_test = ":_cp_app_set_opts_project",
    )
    _kt_compile_plugins_test(
        name = name + "_parc_opts_wired_test",
        size = "small",
        absent_ids = ["org.jetbrains.kotlinx.serialization"],
        expected_ids = ["org.jetbrains.kotlin.parcelize"],
        payload_contains = [
            "parcelize-compiler.jar",
            '"key":"experimentalCodeGeneration"',
            '"value":"true"',
            '"key":"additionalAnnotation"',
            '"value":"dev.rdf.MyParcelize"',
        ],
        target_under_test = ":_cp_app_parc_opts_project",
    )
    _refused_app_test(
        name = name + "_bad_plugin_refused_test",
        size = "small",
        expected = "Kotlin compiler plugin kotlin-allopen-compiler-plugin-2.4.0.jar",
        target_under_test = ":_cp_app_bad_plugin",
    )
    _refused_app_test(
        name = name + "_bad_kotlinx_plugin_refused_test",
        size = "small",
        expected = "Kotlin compiler plugin kotlinx-atomicfu-compiler-plugin-0.25.0.jar",
        target_under_test = ":_cp_app_bad_kotlinx_plugin",
    )
    _refused_app_test(
        name = name + "_bad_option_refused_test",
        size = "small",
        expected = "Kotlin compiler plugin option plugin:org.jetbrains.kotlin.parcelize:unknownOpt=foo",
        target_under_test = ":_cp_app_bad_option",
    )
    _refused_app_test(
        name = name + "_orphan_option_refused_test",
        size = "small",
        expected = "Kotlin compiler plugin option plugin:org.jetbrains.kotlin.parcelize:experimentalCodeGeneration=true",
        target_under_test = ":_cp_app_orphan_option",
    )
    tests += [
        ":" + name + "_plain_not_wired_test",
        ":" + name + "_set_wired_test",
        ":" + name + "_set_opts_wired_test",
        ":" + name + "_parc_opts_wired_test",
        ":" + name + "_bad_plugin_refused_test",
        ":" + name + "_bad_kotlinx_plugin_refused_test",
        ":" + name + "_bad_option_refused_test",
        ":" + name + "_orphan_option_refused_test",
    ]

    # Real kotlinc + kapt stub phase build & runtime test for @Parcelize and serialization_plugin.
    java_library(
        name = "_cp_android_stub",
        srcs = [
            "fixtures/android_compiler_plugins/android/os/Parcel.java",
            "fixtures/android_compiler_plugins/android/os/Parcelable.java",
            "fixtures/android_compiler_plugins/dev/rdf/test/TestMark.java",
        ],
        javacopts = ["-XepDisableAllChecks"],
        tags = ["manual"],
    )
    java_plugin(
        name = "_cp_test_mark_processor",
        srcs = ["fixtures/android_compiler_plugins/dev/rdf/test/TestMarkProcessor.java"],
        generates_api = True,
        javacopts = ["-XepDisableAllChecks"],
        processor_class = "dev.rdf.test.TestMarkProcessor",
        tags = ["manual"],
        deps = [":_cp_android_stub"],
    )
    kt_plugin_cfg(
        name = "_cp_set_cfg",
        options = {"disableIntrinsic": ["true"]},
        plugin = ":_cp_serialization_plugin",
        tags = ["manual"],
    )
    kt_jvm_library(
        name = "_cp_parcelize_kapt_lib",
        srcs = ["fixtures/android_compiler_plugins/dev/rdf/test/Models.kt"],
        plugins = [
            ":_cp_parcelize_plugin",
            ":_cp_set_cfg",
            ":_cp_test_mark_processor",
        ],
        tags = ["manual"],
        deps = [
            ":_cp_android_stub",
            Label("@rules_kotlin//kotlin/compiler:parcelize-runtime"),
        ],
    )
    java_test(
        name = name + "_parcelize_kapt_runtime_test",
        size = "small",
        srcs = ["fixtures/android_compiler_plugins/dev/rdf/test/ParcelizeAndKaptTest.java"],
        javacopts = ["-XepDisableAllChecks"],
        main_class = "dev.rdf.test.ParcelizeAndKaptTest",
        use_testrunner = False,
        deps = [
            ":_cp_android_stub",
            ":_cp_parcelize_kapt_lib",
        ],
    )
    tests.append(":" + name + "_parcelize_kapt_runtime_test")

    native.test_suite(name = name, tests = tests)
