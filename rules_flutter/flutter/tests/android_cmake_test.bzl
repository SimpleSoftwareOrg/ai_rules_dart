"""Unit and analysis tests for `rdf_cmake` and Android model CMake support."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_dart//dart:defs.bzl", "dart_test")
load("//flutter/private/android_model:extension.bzl", "stub_defs_for_test")
load("//flutter/private/android_model:rules.bzl", "CMAKE_EXECUTION_REQUIREMENTS", "rdf_cmake")
load("//flutter/private/android_model:targets.bzl", "cmake_build_type", "native_problems", "variant_problems")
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
    refused = native_problems(":desktop_drop", cmake_proj, [], [])
    asserts.equals(env, 1, len(refused))
    asserts.true(env, "cmake_build" in refused[0], "refusal mentions cmake_build: %s" % refused)
    asserts.true(env, "native_built_elsewhere" in refused[0], "refusal mentions native_built_elsewhere: %s" % refused)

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
        ],
    )
