"""Fixture declaring synthetic `android_model_app` targets for `--@rules_flutter//flutter:android_abis` tests."""

load("//flutter/private/android_model:targets.bzl", "android_model_app")

def _variant(build_type, debuggable, minify, abi_filters, bundle = None):
    d = {
        "application_id": "com.example.abis_fixture",
        "build_config_fields": {},
        "build_type": build_type,
        "debuggable": debuggable,
        "flavors": [],
        "manifest_placeholders": {},
        "min_sdk": 24,
        "minify": minify,
        "namespace": "com.example.abis_fixture",
        "ndk_abi_filters": abi_filters,
        "packaging": {
            "excludes": [],
            "jni_excludes": [],
            "jni_pick_firsts": [],
            "merges": [],
            "pick_firsts": [],
        },
        "proguard_files": [],
        "res_values": {},
        "runtime": "cp_empty",
        "compile": "cp_empty",
        "sources": {
            "assets": [],
            "java": ["app:src"],
            "jni_libs": ["app:jni"],
            "kotlin": [],
            "manifests": ["app:AndroidManifest.xml"],
            "res": [],
        },
        "target_sdk": 35,
        "version_code": 1,
        "version_name": "1.0.0",
    }
    if bundle != None:
        d["bundle"] = bundle
    return d

_ALL_ABIS = ["armeabi-v7a", "arm64-v8a", "x86_64"]

_MODEL = {
    "android_plugins": [],
    "artifacts": {},
    "classpaths": {"cp_empty": []},
    "inputs": {},
    "lock_packages": [],
    "tool_classpaths": {
        "aapt2_linux": ["aapt2"],
        "apksig": ["apksig"],
        "manifest_merger": ["manifest_merger"],
        "r8": ["r8"],
        "r_class_writer": ["r_class_writer"],
        "resource_compiler": ["resource_compiler"],
    },
    "projects": {
        ":app": {
            "build_features": {},
            "build_types": [
                {"crunch_pngs": False, "name": "debug"},
                {"crunch_pngs": False, "name": "profile"},
                {"crunch_pngs": False, "name": "release"},
            ],
            "compile_sdk": "35",
            "dir": "app:.",
            "gradle_plugins": [],
            "type": "application",
            "variants": {
                "debug": _variant("debug", True, False, _ALL_ABIS),
                "debugEmpty": _variant("debug", True, False, []),
                "debugEmptySymbols": _variant("debug", True, False, [], bundle = {"native_debug_symbols": "symbol_table"}),
                "debugSymbols": _variant("debug", True, False, _ALL_ABIS, bundle = {"native_debug_symbols": "symbol_table"}),
                "profile": _variant("profile", False, False, _ALL_ABIS),
                "release": _variant("release", False, True, _ALL_ABIS),
            },
        },
    },
    "tools": {"agp": "9.1.1"},
}

_INFO = {
    "app_dir": "",
    "host_os": "linux",
    "model_label": "//:android_model.json",
    "pin_command": "bazel run //:android_pin",
}

def declare_android_debug_abis_fixture(name = "android_debug_abis_fixture"):
    """Declares the synthetic `android_model_app` targets used by `android_debug_abis_test`.

    Args:
      name: unused macro identifier required by Buildifier; all fixture targets use fixed names.
    """
    android_model_app(
        name = "dbg_app",
        application = ":flutter_app",
        hub = ":",
        info = _INFO,
        model = _MODEL,
        tags = ["manual"],
        variant = "debug",
    )

    android_model_app(
        name = "x64_only_dbg_app",
        abis = ["x86_64"],
        application = ":flutter_app",
        hub = ":",
        info = _INFO,
        model = _MODEL,
        tags = ["manual"],
        variant = "debug",
    )

    android_model_app(
        name = "empty_abis_dbg_app",
        application = ":flutter_app",
        hub = ":",
        info = _INFO,
        model = _MODEL,
        tags = ["manual"],
        variant = "debugEmpty",
    )

    android_model_app(
        name = "rel_app",
        application = ":flutter_app",
        hub = ":",
        info = _INFO,
        model = _MODEL,
        tags = ["manual"],
        variant = "release",
    )

    android_model_app(
        name = "x64_only_rel_app",
        abis = ["x86_64"],
        application = ":flutter_app",
        hub = ":",
        info = _INFO,
        model = _MODEL,
        tags = ["manual"],
        variant = "release",
    )

    android_model_app(
        name = "prof_app",
        application = ":flutter_app",
        hub = ":",
        info = _INFO,
        model = _MODEL,
        tags = ["manual"],
        variant = "profile",
    )

    android_model_app(
        name = "sym_dbg_app",
        application = ":flutter_app",
        hub = ":",
        info = _INFO,
        model = _MODEL,
        tags = ["manual"],
        variant = "debugSymbols",
    )

    android_model_app(
        name = "empty_sym_dbg_app",
        application = ":flutter_app",
        hub = ":",
        info = _INFO,
        model = _MODEL,
        tags = ["manual"],
        variant = "debugEmptySymbols",
    )
