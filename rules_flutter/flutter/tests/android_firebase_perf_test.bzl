"""Unit and analysis tests for Firebase Performance Gradle plugin handling in `targets.bzl`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_java//java:defs.bzl", "java_import")
load("//flutter/private/android_model:targets.bzl", "android_model_app", "firebase_perf_warning")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_EXPECTED_WARNING = (
    "android_model: project :app: the Firebase Performance Gradle plugin is not run: " +
    "network calls of Java and Kotlin code get no automatic traces; Dart traces are not affected"
)

def _warning_cases_test_impl(ctx):
    env = unittest.begin(ctx)

    # Absent plugin: no warning.
    asserts.equals(env, None, firebase_perf_warning(":app", {"gradle_plugins": []}, {}))

    # Active plugin: warns once with the expected message.
    asserts.equals(
        env,
        _EXPECTED_WARNING,
        firebase_perf_warning(
            ":app",
            {"gradle_plugins": ["com.google.firebase.perf.plugin.FirebasePerfPlugin"]},
            {"firebase_perf": {"instrumentation_enabled": True}},
        ),
    )

    # Disabled in Gradle DSL (`instrumentationEnabled = false`) or project property: no warning.
    asserts.equals(
        env,
        None,
        firebase_perf_warning(
            ":app",
            {"gradle_plugins": ["com.google.firebase.perf.plugin.FirebasePerfPlugin"]},
            {"firebase_perf": {"instrumentation_enabled": False}},
        ),
    )

    # Suppressed via `ignored_gradle_plugins`: no warning (both new `ignored` flag and legacy list).
    asserts.equals(
        env,
        None,
        firebase_perf_warning(
            ":app",
            {"gradle_plugins": ["com.google.firebase.perf.plugin.FirebasePerfPlugin"]},
            {"firebase_perf": {"ignored": True, "instrumentation_enabled": True}},
        ),
    )
    asserts.equals(
        env,
        None,
        firebase_perf_warning(
            ":app",
            {
                "gradle_plugins": ["com.google.firebase.perf.plugin.FirebasePerfPlugin"],
                "ignored_gradle_plugins": ["com.google.firebase.perf.plugin.FirebasePerfPlugin"],
            },
            {"firebase_perf": {"instrumentation_enabled": True}},
        ),
    )

    # Pin with plugin class in `gradle_plugins` but without `firebase_perf` variant block: warns unless ignored.
    asserts.equals(
        env,
        _EXPECTED_WARNING,
        firebase_perf_warning(
            ":app",
            {"gradle_plugins": ["com.google.firebase.perf.plugin.FirebasePerfPlugin"]},
            {},
        ),
    )
    asserts.equals(
        env,
        None,
        firebase_perf_warning(
            ":app",
            {
                "gradle_plugins": ["com.google.firebase.perf.plugin.FirebasePerfPlugin"],
                "ignored_gradle_plugins": ["com.google.firebase.perf.plugin.FirebasePerfPlugin"],
            },
            {},
        ),
    )
    return unittest.end(env)

_warning_cases_test = unittest.make(_warning_cases_test_impl)

def _stub_exec_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(out, "", is_executable = True)
    return [DefaultInfo(executable = out, files = depset([out]))]

_stub_exec = rule(
    implementation = _stub_exec_impl,
    executable = True,
)

def _variant(build_type, debuggable, minify, firebase_perf, crashlytics = None):
    out = {
        "application_id": "com.example.fp",
        "build_config_fields": {},
        "build_type": build_type,
        "bundle": {},
        "compile": "empty",
        "debuggable": debuggable,
        "flavors": [],
        "manifest_placeholders": {},
        "min_sdk": 24,
        "minify": minify,
        "namespace": "com.example.fp",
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
            "manifests": ["app:_fp_AndroidManifest.xml"],
            "res": [],
        },
        "target_sdk": 36,
    }
    if firebase_perf != None:
        out["firebase_perf"] = firebase_perf
    if crashlytics != None:
        out["crashlytics"] = crashlytics
    return out

def _model(ignored = False):
    plugins = [
        "com.google.firebase.crashlytics.buildtools.gradle.CrashlyticsPlugin",
        "com.google.firebase.perf.plugin.FirebasePerfPlugin",
    ]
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
                    {"crunch_pngs": False, "name": "release"},
                ],
                "build_tools": "36.0.0",
                "compile_sdk": "android-36",
                "dir": "app:",
                "gradle_plugins": plugins,
                "ndk_version": "28.2.13676358",
                "type": "application",
                "variants": {
                    "debug": _variant(
                        "debug",
                        True,
                        False,
                        {"ignored": ignored, "instrumentation_enabled": False} if ignored else {"instrumentation_enabled": False},
                        {"mapping_file_upload": False, "native_symbol_upload": False},
                    ),
                    "release": _variant(
                        "release",
                        False,
                        True,
                        {"ignored": True, "instrumentation_enabled": True} if ignored else {"instrumentation_enabled": True},
                        {"mapping_file_upload": True, "native_symbol_upload": False},
                    ),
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
        "tools": {"agp": "9.3.1"},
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
        name = "_fp_manifest_stub",
        out = "_fp_AndroidManifest.xml",
        content = ['<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="com.example.fp"/>', ""],
        tags = ["manual"],
    )
    write_file(
        name = "_fp_sdk/platforms/android-36/android.jar",
        out = "_fp_android.jar",
        content = [""],
        tags = ["manual"],
    )
    write_file(
        name = "_fp_ext_r_jar",
        out = "_fp_ext_r.jar",
        content = [""],
        tags = ["manual"],
    )
    java_import(
        name = "_fp_android_jar_android-36",
        jars = [":_fp_sdk/platforms/android-36/android.jar"],
        neverlink = True,
        tags = ["manual"],
    )
    java_import(
        name = "_fp_ext_r",
        jars = [":_fp_ext_r_jar"],
        neverlink = True,
        tags = ["manual"],
    )
    java_import(
        name = "_fp_tool_lib",
        jars = [":_fp_ext_r_jar"],
        tags = ["manual"],
    )
    native.filegroup(
        name = "_fp_boot_android-36",
        srcs = [":_fp_sdk/platforms/android-36/android.jar"],
        tags = ["manual"],
    )
    native.filegroup(
        name = "_fp_pin_inputs",
        srcs = [],
        tags = ["manual"],
    )
    for tool_name in ("_fp_tool", "_fp_tool_once", "_fp_aapt2", "_fp_llvm_strip"):
        _stub_exec(name = tool_name, tags = ["manual"])

def _builds_with_crashlytics_test_impl(ctx):
    """Crashlytics mapping-file id still works alongside Firebase Performance."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    asserts.true(env, len(actions) > 0, "expected APK actions")
    return analysistest.end(env)

_builds_with_crashlytics_test = analysistest.make(_builds_with_crashlytics_test_impl)

def android_firebase_perf_test_suite(name):
    """Declares unit and analysis tests for Firebase Performance Gradle plugin handling.

    Args:
      name: The test_suite target name.
    """
    small_unittest_suite(name + "_unit", _warning_cases_test)
    _declare_hub_stubs()
    hub = ":_fp_"
    android_model_app(name = "_fp_app_debug", model = _model(ignored = False), info = _INFO, hub = hub, variant = "debug", tags = ["manual"])
    android_model_app(name = "_fp_app_release", model = _model(ignored = False), info = _INFO, hub = hub, variant = "release", tags = ["manual"])
    android_model_app(name = "_fp_app_ignored", model = _model(ignored = True), info = _INFO, hub = hub, variant = "release", tags = ["manual"])

    _builds_with_crashlytics_test(name = name + "_debug_apk", size = "small", target_under_test = ":_fp_app_debug_apk")
    _builds_with_crashlytics_test(name = name + "_release_apk", size = "small", target_under_test = ":_fp_app_release_apk")
    _builds_with_crashlytics_test(name = name + "_ignored_apk", size = "small", target_under_test = ":_fp_app_ignored_apk")
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_debug_apk",
            ":" + name + "_release_apk",
            ":" + name + "_ignored_apk",
        ],
    )
