"""Unit and analysis tests for `rdf_cmake` and Android model CMake support."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_dart//dart:defs.bzl", "dart_test")
load("@rules_java//java:defs.bzl", "java_import", "java_library")
load("//flutter/private/android_model:extension.bzl", "stub_defs_for_test")
load("//flutter/private/android_model:names.bzl", "project_target")
load("//flutter/private/android_model:rules.bzl", "CMAKE_EXECUTION_REQUIREMENTS", "rdf_cmake", "rdf_dex")
load("//flutter/private/android_model:targets.bzl", "android_model_app", "cmake_build_type", "native_problems", "variant_problems")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _exec_reqs_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, {"block-network": "1"}, CMAKE_EXECUTION_REQUIREMENTS)
    return unittest.end(env)

def _native_problems_test_impl(ctx):
    env = unittest.begin(ctx)
    cmake_proj = {
        "external_native_build": {"cmake": "pub:hosted/pub.dev/desktop_drop-0.5.0/android/CMakeLists.txt"},
    }
    app_dummy = {
        "external_native_build": {"cmake": "flutter:packages/flutter_tools/gradle/src/main/scripts/CMakeLists.txt"},
    }
    ndk_build_proj = {
        "external_native_build": {"ndk_build": "app:android/jni/Android.mk"},
    }

    asserts.equals(env, [], native_problems(":app", app_dummy, [], []))
    app_cmake_proj = {
        "external_native_build": {"cmake": "app:android/app/CMakeLists.txt"},
    }
    app_refused = native_problems(":app", app_cmake_proj, [], [])
    asserts.equals(env, 1, len(app_refused))
    asserts.equals(env, [], native_problems(":app", app_cmake_proj, [], [":app"]))

    refused = native_problems(":desktop_drop", cmake_proj, [], [])
    asserts.equals(env, 1, len(refused))
    asserts.true(env, "cmake_build" in refused[0], "refusal mentions cmake_build: %s" % refused)
    asserts.true(env, "native_built_elsewhere" in refused[0], "refusal mentions native_built_elsewhere: %s" % refused)
    asserts.true(
        env,
        refused[0].find("cmake_build") < refused[0].find("native_built_elsewhere"),
        "refusal names cmake_build before native_built_elsewhere: %s" % refused[0],
    )

    asserts.equals(env, [], native_problems(":desktop_drop", cmake_proj, [], [":desktop_drop"]))
    asserts.equals(env, [], native_problems(":desktop_drop", cmake_proj, [":desktop_drop"], []))
    asserts.equals(env, 1, len(native_problems(":old", ndk_build_proj, [], [":old"])), "ndk-build is not accepted by cmake_build")
    return unittest.end(env)

def _prefab_and_build_type_test_impl(ctx):
    env = unittest.begin(ctx)
    base_v = {
        "build_type": "debug",
        "debuggable": True,
        "sources": {"aidl": [], "shaders": [], "java_resources": [], "kotlin": []},
        "kotlin": {},
        "runtime": "cp_empty",
        "compile": "cp_empty",
    }
    model = {"classpaths": {"cp_empty": []}}
    proj_prefab = {
        "type": "library",
        "build_features": {"prefab": True},
        "gradle_plugins": [],
        "external_native_build": {"cmake": "ws:plugin/android/CMakeLists.txt"},
    }
    probs = variant_problems(model, ":prefab_plugin", proj_prefab, base_v)
    asserts.true(env, len(probs) == 1 and "prefab" in probs[0] and "CMake" in probs[0], "prefab CMake refused: %s" % probs)

    proj_enb_prefab = {
        "type": "library",
        "build_features": {},
        "gradle_plugins": [],
        "external_native_build": {"cmake": "ws:plugin/android/CMakeLists.txt"},
    }
    v_enb_prefab = dict(base_v, external_native_build = {"prefab": True})
    probs2 = variant_problems(model, ":prefab_plugin", proj_enb_prefab, v_enb_prefab)
    asserts.true(env, len(probs2) == 1 and "prefab" in probs2[0], "variant external_native_build.prefab refused: %s" % probs2)

    asserts.equals(env, "Debug", cmake_build_type({"build_type": "debug", "debuggable": True}, {}))
    asserts.equals(env, "RelWithDebInfo", cmake_build_type({"build_type": "release", "debuggable": False}, {}))
    asserts.equals(env, "MinSizeRel", cmake_build_type({"build_type": "minSizeRel", "debuggable": False}, {}))
    asserts.equals(env, "Release", cmake_build_type({"build_type": "release", "debuggable": False}, {"arguments": ["-DCMAKE_BUILD_TYPE=release"]}))
    asserts.true(env, 'kwargs.get("cmake_build")' in stub_defs_for_test and '"_cmake"' in stub_defs_for_test)
    return unittest.end(env)

def _cmake_action_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "RdfCmake"]
    asserts.equals(env, 1, len(actions), "expected one RdfCmake action")
    if actions:
        a = actions[0]
        for expected in ("cmake", "--abi", "arm64-v8a", "--platform", "android-24", "--stl", "c++_static", "--build-type", "RelWithDebInfo", "--arg", "-DFOO=1", "--cflag", "-Wall", "--cppflag", "-std=c++17", "--target", "demo"):
            asserts.true(env, expected in a.argv, "expected %s in argv: %s" % (expected, a.argv))
        inputs = [f.basename for f in a.inputs.to_list()]
        for expected in ("CMakeLists.txt", "android.toolchain.cmake", "outside.c", "ndk_dummy", "cmake_dummy"):
            asserts.true(env, expected in inputs, "expected %s in inputs: %s" % (expected, inputs))
        outputs = a.outputs.to_list()
        asserts.equals(env, 1, len(outputs))
        asserts.true(env, outputs[0].is_directory, "rdf_cmake output must be a directory")
        asserts.equals(env, outputs, target[DefaultInfo].files.to_list())
        asserts.equals(env, outputs, target[DefaultInfo].default_runfiles.files.to_list())
    return analysistest.end(env)

def _error_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.expected)
    return analysistest.end(env)

_exec_reqs_test = unittest.make(_exec_reqs_test_impl)
_native_problems_test = unittest.make(_native_problems_test_impl)
_prefab_and_build_type_test = unittest.make(_prefab_and_build_type_test_impl)
_cmake_action_test = analysistest.make(_cmake_action_test_impl)
_error_test = analysistest.make(
    _error_test_impl,
    attrs = {"expected": attr.string(mandatory = True)},
    expect_failure = True,
)

def _argv_contains_all_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [
        a
        for a in analysistest.target_actions(env)
        if not ctx.attr.mnemonic or a.mnemonic == ctx.attr.mnemonic
    ]
    asserts.true(env, len(actions) > 0, "expected action with mnemonic %r" % ctx.attr.mnemonic)
    joined = "\n".join([" ".join(a.argv) for a in actions])
    for needle in ctx.attr.expected:
        asserts.true(env, needle in joined, "expected %r in argv:\n%s" % (needle, joined))
    for needle in ctx.attr.absent:
        asserts.false(env, needle in joined, "unexpected %r in argv:\n%s" % (needle, joined))
    return analysistest.end(env)

_argv_contains_all_test = analysistest.make(
    _argv_contains_all_test_impl,
    attrs = {
        "absent": attr.string_list(default = []),
        "expected": attr.string_list(mandatory = True),
        "mnemonic": attr.string(default = ""),
    },
)

def _pkg_cmake_app_model():
    base_sources = {
        "aidl": [],
        "assets": [],
        "baseline_profiles": [],
        "java": ["app:fixtures/android_compiler_plugins/dev/rdf/test"],
        "java_resources": [],
        "jni_libs": [],
        "kotlin": [],
        "manifests": ["app:android_cmake_pkg_AndroidManifest.xml"],
        "res": [],
        "shaders": [],
    }
    base_pkg = {
        "dex_use_legacy": False,
        "excludes": [],
        "jni_excludes": [],
        "jni_keep_debug_symbols": ["**/libkeep.so"],
        "jni_pick_firsts": ["**/libc++_shared.so"],
        "merges": [],
        "pick_firsts": [],
    }
    app_variants = {}
    for vname, btype, dbg in (("release", "release", False), ("debug", "debug", True)):
        app_variants[vname] = {
            "annotation_processor_args": {},
            "application_id": "dev.rdf.cmakepkg",
            "build_config_fields": {},
            "build_type": btype,
            "bundle": {"native_debug_symbols": "symbol_table"},
            "compile": "cp_rel",
            "consumer_proguard_files": [],
            "debuggable": dbg,
            "external_native_build": {
                "abi_filters": ["armeabi-v7a", "arm64-v8a"],
                "arguments": [],
                "c_flags": [],
                "cmake_version": "3.22.1",
                "cpp_flags": [],
                "platform": "android-24",
                "stl": "c++_shared",
                "targets": [],
            },
            "flavors": [],
            "javac_args": [],
            "kotlin": {},
            "ksp_args": {},
            "manifest_placeholders": {},
            "min_sdk": 24,
            "minify": False,
            "namespace": "dev.rdf.cmakepkg",
            "ndk_abi_filters": ["armeabi-v7a", "arm64-v8a"],
            "packaging": base_pkg,
            "proguard_files": [],
            "res_values": {},
            "runtime": "cp_rel",
            "sources": base_sources,
            "target_sdk": 35,
            "version_code": 1,
            "version_name": "1.0.0",
        }
    plug_v = {
        "annotation_processor_args": {},
        "build_config_fields": {},
        "build_type": "release",
        "compile": "cp_empty",
        "consumer_proguard_files": [],
        "debuggable": False,
        "external_native_build": {
            "abi_filters": ["arm64-v8a"],
            "arguments": [],
            "c_flags": [],
            "cmake_version": "3.22.1",
            "cpp_flags": [],
            "platform": "android-24",
            "stl": "c++_shared",
            "targets": [],
        },
        "flavors": [],
        "javac_args": [],
        "kotlin": {},
        "ksp_args": {},
        "manifest_placeholders": {},
        "min_sdk": 24,
        "minify": False,
        "namespace": "dev.rdf.cmakeplug",
        "ndk_abi_filters": ["arm64-v8a"],
        "packaging": base_pkg,
        "proguard_files": [],
        "res_values": {},
        "runtime": "cp_empty",
        "sources": dict(base_sources, manifests = ["ws:plug/AndroidManifest.xml"]),
    }
    return {
        "android_plugins": [],
        "artifacts": {},
        "classpaths": {
            "cp_empty": [],
            "cp_rel": ["project::cmake_plugin@release"],
        },
        "generated_sources": {},
        "inputs": {},
        "lock_packages": [],
        "projects": {
            ":app": {
                "build_features": {},
                "build_tools": "35.0.0",
                "build_types": [
                    {"crunch_pngs": False, "debuggable": False, "minify": False, "name": "release", "shrink_resources": False},
                    {"crunch_pngs": False, "debuggable": True, "minify": False, "name": "debug", "shrink_resources": False},
                ],
                "compile_sdk": "35",
                "dir": "app:android/app",
                "external_native_build": {"cmake": "app:android/app/CMakeLists.txt", "cmake_version": "3.22.1"},
                "gradle_plugins": [],
                "java": {"core_library_desugaring": False, "source": "17", "target": "17"},
                "namespace": "dev.rdf.cmakepkg",
                "ndk_version": "28.2.13676358",
                "type": "application",
                "variants": app_variants,
            },
            ":cmake_plugin": {
                "build_features": {},
                "build_tools": "35.0.0",
                "build_types": [{"crunch_pngs": False, "debuggable": False, "minify": False, "name": "release", "shrink_resources": False}],
                "compile_sdk": "35",
                "dir": "ws:plug",
                "external_native_build": {"cmake": "ws:plug/CMakeLists.txt", "cmake_version": "3.22.1"},
                "gradle_plugins": [],
                "java": {"core_library_desugaring": False, "source": "17", "target": "17"},
                "namespace": "dev.rdf.cmakeplug",
                "type": "library",
                "variants": {"release": plug_v},
            },
        },
        "proguard_texts": {},
        "pub_packages": {},
        "tool_classpaths": {
            "aapt2_linux": ["x"],
            "apksig": ["x"],
            "manifest_merger": ["x"],
            "r8": ["x"],
            "r_class_writer": ["x"],
            "resource_compiler": ["x"],
        },
        "tools": {"agp": "9.1.1"},
    }

def _pkg_cmake_hub(name, hub_prefix, tool_bin, cmake_bin, ninja_bin, toolchain, cmakelists, dummy_ndk, dummy_cmake):
    empty_fg = hub_prefix + "empty"
    native.filegroup(name = empty_fg, srcs = [], tags = ["manual"])
    jar_target = hub_prefix + "stub_jar"
    write_file(name = jar_target, out = name + "_gen/stub.jar", content = ["stub"], tags = ["manual"])
    java_import(name = hub_prefix + "stub_java", jars = [":" + jar_target], tags = ["manual"])
    for alias_name, target in (
        ("tool", tool_bin),
        ("tool_once", tool_bin),
        ("aapt2", tool_bin),
        ("llvm_strip", tool_bin),
        ("llvm_objcopy", tool_bin),
        ("cmake_bin_3_22_1", cmake_bin),
        ("ninja_bin_3_22_1", ninja_bin),
        ("ndk_toolchain", toolchain),
        ("android_jar_35", ":" + hub_prefix + "stub_java"),
        ("sdk/platforms/35/android.jar", ":" + jar_target),
        ("ext_r", ":" + hub_prefix + "stub_java"),
        ("boot_35", ":" + jar_target),
        ("pin_inputs", ":" + empty_fg),
        ("pin_optional_inputs", ":" + empty_fg),
        ("pin_workspace_inputs", ":" + empty_fg),
        ("cmake_files_3_22_1", dummy_cmake),
        ("ndk_cmake_files", dummy_ndk),
    ):
        native.alias(name = hub_prefix + alias_name, actual = target, tags = ["manual"])

    plug_stem = project_target(":cmake_plugin", "release")
    for suffix, target in (
        ("_r", ":" + empty_fg),
        ("_res_files", ":" + empty_fg),
        ("_assets", ":" + empty_fg),
        ("_native", ":" + empty_fg),
        ("_consumer_rules", ":" + empty_fg),
        ("_profiles", ":" + empty_fg),
        ("_cmake_srcs", ":" + empty_fg),
        ("_cmake_lists", cmakelists),
    ):
        native.alias(name = hub_prefix + plug_stem + suffix, actual = target, tags = ["manual"])
    java_library(name = hub_prefix + plug_stem, exports = [":" + hub_prefix + "stub_java"], tags = ["manual"])
    for cfg in ("m24", "m24d", "m24r"):
        rdf_dex(
            name = hub_prefix + plug_stem + "_dex_" + cfg,
            deps = [],
            min_sdk = 24,
            debuggable = cfg == "m24d",
            store = False,
            android_jar = ":" + jar_target,
            tool = tool_bin,
            tags = ["manual"],
        )

def _declare_cmake_packaging_tests(name):
    hub_prefix = name + "_hub_"
    _pkg_cmake_hub(
        name,
        hub_prefix,
        ":" + name + "_tool_bin",
        ":" + name + "_cmake_bin",
        ":" + name + "_ninja_bin",
        ":" + name + "_toolchain",
        ":" + name + "_cmakelists",
        ":" + name + "_ndk_dummy",
        ":" + name + "_cmake_dummy",
    )
    write_file(
        name = name + "_app_manifest",
        out = "android_cmake_pkg_AndroidManifest.xml",
        content = ['<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="dev.rdf.cmakepkg"/>'],
        tags = ["manual"],
    )
    write_file(
        name = name + "_app_cmakelists",
        out = "android/app/CMakeLists.txt",
        content = ["cmake_minimum_required(VERSION 3.10)", "project(appnative C)", ""],
        tags = ["manual"],
    )
    model = _pkg_cmake_app_model()
    info = {
        "app_dir": "flutter/tests",
        "cmake": {"3.22.1": {"cmake": "sdk/cmake/3.22.1/bin/cmake", "ninja": "sdk/cmake/3.22.1/bin/ninja", "version": "3.22.1"}},
        "cmake_missing": {},
        "exe": "",
        "host_os": "linux",
        "lambda_stubs": {"35": "sdk/platforms/35/core-for-system-modules.jar"},
        "model_label": "//flutter/tests:android_model.json",
        "ndk_host": "linux-x86_64",
        "pin_command": "bazel run //:android_pin",
        "sdk": "/fake/sdk",
    }
    hub = ":" + hub_prefix

    rel_app = name + "_app_rel"
    android_model_app(
        name = rel_app,
        model = model,
        info = info,
        hub = hub,
        variant = "release",
        split_per_abi = True,
        cmake_build = [":app", ":cmake_plugin"],
        page_size_check = "error",
        tags = ["manual"],
    )
    dbg_app = name + "_app_dbg"
    android_model_app(
        name = dbg_app,
        model = model,
        info = info,
        hub = hub,
        variant = "debug",
        cmake_build = [":app", ":cmake_plugin"],
        tags = ["manual"],
    )

    _argv_contains_all_test(
        name = name + "_native_dir_arm64_wiring",
        size = "small",
        target_under_test = ":" + rel_app + "_cmake_native_dir_arm64_v8a",
        mnemonic = "RdfNativeDir",
        expected = [
            "nativedir",
            "--abi arm64-v8a",
            "--keep-debug-symbols=**/libkeep.so",
            "--jni-pick-first=**/libc++_shared.so",
            "--symbols-out",
            "p_app__release_cmake_arm64_v8a",
            "p_cmake_plugin__release_cmake_arm64_v8a",
        ],
    )
    _argv_contains_all_test(
        name = name + "_native_dir_armeabi_abi_filter",
        size = "small",
        target_under_test = ":" + rel_app + "_cmake_native_dir_armeabi_v7a",
        mnemonic = "RdfNativeDir",
        expected = ["p_app__release_cmake_armeabi_v7a"],
        absent = ["p_cmake_plugin__release_cmake_armeabi_v7a"],
    )
    _argv_contains_all_test(
        name = name + "_apk_packages_cmake",
        size = "small",
        target_under_test = ":" + rel_app + "_apk",
        mnemonic = "RdfApk",
        expected = [
            rel_app + "_cmake_native_dir_arm64_v8a.zip",
            rel_app + "_cmake_native_dir_armeabi_v7a.zip",
        ],
    )
    _argv_contains_all_test(
        name = name + "_per_abi_apk_filters_other_abi",
        size = "small",
        target_under_test = ":" + rel_app + "_apk_armeabi_v7a",
        mnemonic = "RdfApk",
        expected = [rel_app + "_cmake_native_dir_armeabi_v7a.zip"],
        absent = [rel_app + "_cmake_native_dir_arm64_v8a.zip"],
    )
    _argv_contains_all_test(
        name = name + "_debug_base_packages_cmake",
        size = "small",
        target_under_test = ":" + dbg_app + "_base",
        mnemonic = "RdfApk",
        expected = [
            dbg_app + "_cmake_native_dir_arm64_v8a.zip",
            dbg_app + "_cmake_native_dir_armeabi_v7a.zip",
        ],
    )
    _argv_contains_all_test(
        name = name + "_bundle_packages_cmake_and_symbols",
        size = "small",
        target_under_test = ":" + rel_app + "_bundle",
        mnemonic = "RdfBundle",
        expected = [
            rel_app + "_cmake_native_dir_arm64_v8a.zip",
            rel_app + "_cmake_native_dir_arm64_v8a_symbols.zip",
            rel_app + "_cmake_native_dir_armeabi_v7a.zip",
            rel_app + "_cmake_native_dir_armeabi_v7a_symbols.zip",
        ],
    )
    _argv_contains_all_test(
        name = name + "_page_size_checks_cmake",
        size = "small",
        target_under_test = ":" + rel_app + "_page_size_check",
        mnemonic = "RdfPageSizeCheck",
        expected = [
            "--level error",
            "--lib lib/arm64-v8a/",
            "--lib-origin=Gradle project :app (cmake_build)",
            "--lib-origin=Gradle project :cmake_plugin (cmake_build)",
        ],
    )
    return [
        ":" + name + "_native_dir_arm64_wiring",
        ":" + name + "_native_dir_armeabi_abi_filter",
        ":" + name + "_apk_packages_cmake",
        ":" + name + "_per_abi_apk_filters_other_abi",
        ":" + name + "_debug_base_packages_cmake",
        ":" + name + "_bundle_packages_cmake_and_symbols",
        ":" + name + "_page_size_checks_cmake",
    ]

def android_cmake_test_suite(name):
    """Defines unit and analysis tests for `rdf_cmake` and CMake model handling.

    Args:
      name: The test_suite target name.
    """
    write_file(name = name + "_cmake_bin", out = name + "_gen/cmake", content = ["#!/bin/sh", "exit 0", ""], is_executable = True)
    write_file(name = name + "_ninja_bin", out = name + "_gen/ninja", content = ["#!/bin/sh", "exit 0", ""], is_executable = True)
    write_file(
        name = name + "_tool_bin",
        out = name + "_gen/tool",
        content = [
            "#!/bin/sh",
            'for a in "$@"; do case "$a" in @*) set -- $(cat "${a#@}") ;; esac; done',
            'while [ "$#" -gt 0 ]; do',
            '  if [ "$1" = "--out" ]; then mkdir -p "$2" && : > "$2/libdemo.so"; exit 0; fi',
            "  shift",
            "done",
            "exit 1",
            "",
        ],
        is_executable = True,
    )
    write_file(name = name + "_toolchain", out = name + "_gen/android.toolchain.cmake", content = ["# toolchain", ""])
    write_file(name = name + "_cmakelists", out = name + "_gen/android/CMakeLists.txt", content = ["project(t C)", ""])
    write_file(name = name + "_outside_src", out = name + "_gen/src/outside.c", content = ["int x(void) { return 1; }", ""])
    write_file(name = name + "_ndk_dummy", out = name + "_gen/ndk_dummy", content = ["ok", ""])
    write_file(name = name + "_cmake_dummy", out = name + "_gen/cmake_dummy", content = ["ok", ""])

    rdf_cmake(
        name = name + "_subject",
        abi = "arm64-v8a",
        arguments = ["-DFOO=1"],
        build_type = "RelWithDebInfo",
        c_flags = ["-Wall"],
        cmake = ":" + name + "_cmake_bin",
        cmake_files = [":" + name + "_cmake_dummy"],
        cmake_lists = ":" + name + "_cmakelists",
        cmake_version = "3.22.1",
        cpp_flags = ["-std=c++17"],
        ndk_files = [":" + name + "_ndk_dummy"],
        ninja = ":" + name + "_ninja_bin",
        platform = "android-24",
        project = ":demo",
        srcs = [":" + name + "_outside_src"],
        stl = "c++_static",
        tags = ["manual"],
        targets = ["demo"],
        tool = ":" + name + "_tool_bin",
        toolchain = ":" + name + "_toolchain",
    )
    rdf_cmake(
        name = name + "_missing_cmake",
        abi = "arm64-v8a",
        cmake_lists = ":" + name + "_cmakelists",
        cmake_version = "3.99.0",
        platform = "android-24",
        project = ":demo",
        tags = ["manual"],
        tool = ":" + name + "_tool_bin",
        toolchain = ":" + name + "_toolchain",
    )
    rdf_cmake(
        name = name + "_prefab",
        abi = "arm64-v8a",
        cmake = ":" + name + "_cmake_bin",
        cmake_lists = ":" + name + "_cmakelists",
        cmake_version = "3.22.1",
        ninja = ":" + name + "_ninja_bin",
        platform = "android-24",
        prefab = True,
        project = ":demo",
        tags = ["manual"],
        tool = ":" + name + "_tool_bin",
        toolchain = ":" + name + "_toolchain",
    )

    _cmake_action_test(name = name + "_action", size = "small", target_under_test = ":" + name + "_subject")
    _error_test(
        name = name + "_missing_cmake_error",
        expected = 'sdkmanager "cmake;3.99.0"',
        size = "small",
        target_under_test = ":" + name + "_missing_cmake",
    )
    _error_test(
        name = name + "_prefab_error",
        expected = "prefab",
        size = "small",
        target_under_test = ":" + name + "_prefab",
    )

    small_unittest_suite(
        name + "_unit",
        _exec_reqs_test,
        _native_problems_test,
        _prefab_and_build_type_test,
    )

    native.filegroup(
        name = name + "_fg",
        srcs = [":" + name + "_subject"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_runfiles_dart",
        out = name + "_gen/runfiles_test.dart",
        content = [
            "import 'dart:io';",
            "",
            "void main() {",
            "  final root = Directory(Platform.environment['TEST_SRCDIR']!);",
            "  final hits = root",
            "      .listSync(recursive: true, followLinks: true)",
            "      .whereType<File>()",
            "      .where((f) => f.uri.path.endsWith('/libdemo.so'))",
            "      .toList();",
            "  if (hits.isEmpty) throw StateError('missing libdemo.so in runfiles');",
            "}",
            "",
        ],
        tags = ["manual"],
    )
    dart_test(
        name = name + "_runfiles_test",
        size = "small",
        data = [":" + name + "_fg"],
        main = ":" + name + "_runfiles_dart",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_action",
            ":" + name + "_missing_cmake_error",
            ":" + name + "_prefab_error",
            ":" + name + "_runfiles_test",
        ] + _declare_cmake_packaging_tests(name),
    )
