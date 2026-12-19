"""Analysis and unit tests for `pub:git/` plugins in `android_model` (`targets.bzl`, `extension.bzl`)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_java//java:defs.bzl", "java_import")
load("//flutter/private/android_model:rules.bzl", "rdf_pin_check")
load("//flutter/private/android_model:targets.bzl", "android_model_app", "model_path")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_GIT_SHA = "56f97d516e642f41dd628107d95f87a3c05e0678"

def _stub_exec_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(out, "", is_executable = True)
    return [DefaultInfo(executable = out, files = depset([out]))]

_stub_exec = rule(
    implementation = _stub_exec_impl,
    executable = True,
)

def _model_path_git_test_impl(ctx):
    """`targets.bzl` `_path` resolves `pub:git/...` paths for hub projects and ignores them for local app."""
    env = unittest.begin(ctx)
    info = {"app_dir": "apps/my_app"}
    asserts.equals(
        env,
        "pub/git/mono-1111/pkgs/git_plugin/android",
        model_path("pub:git/mono-1111/pkgs/git_plugin/android", False, info),
    )
    asserts.equals(
        env,
        "pub/git/mono-1111/shared/java",
        model_path("pub:git/mono-1111/shared/java", False, info),
    )
    asserts.equals(
        env,
        None,
        model_path("pub:git/mono-1111/pkgs/git_plugin/android", True, info),
    )
    return unittest.end(env)

_model_path_git_test = unittest.make(_model_path_git_test_impl)

def _pin_check_git_commit_test_impl(ctx):
    """`RdfPinCheck` receives `<name> <version> <commit>` for git plugins and passes hosted pins unchanged."""
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "RdfPinCheck"]
    asserts.equals(env, 1, len(actions), "expected one RdfPinCheck action")
    argv = actions[0].argv
    asserts.true(
        env,
        "--plugin=git_plugin 1.0.0 " + _GIT_SHA in argv,
        "expected git plugin commit in RdfPinCheck argv: %s" % argv,
    )
    asserts.true(
        env,
        "--plugin=hosted_plugin 2.0.0" in argv,
        "expected hosted plugin without commit in RdfPinCheck argv: %s" % argv,
    )
    asserts.true(
        env,
        "--pin-records-packages" in argv and "--pin-package=dart_only 0.1.0" in argv,
        "expected lock_packages in RdfPinCheck argv: %s" % argv,
    )
    return analysistest.end(env)

_pin_check_git_commit_test = analysistest.make(_pin_check_git_commit_test_impl)

def _assets_git_root_test_impl(ctx):
    """`android_model_app` maps `pub:git/` plugin asset directories through `_path` into `RdfZip`."""
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "RdfZip"]
    asserts.equals(env, 1, len(actions), "expected one RdfZip action")
    argv = actions[0].argv
    asserts.true(
        env,
        any([
            a.startswith("assets/hello.txt=") and
            a.endswith("/pub/git/mono-1111/pkgs/git_plugin/android/assets/hello.txt")
            for a in argv
        ]),
        "expected pub/git asset entry in RdfZip argv: %s" % argv,
    )
    return analysistest.end(env)

_assets_git_root_test = analysistest.make(_assets_git_root_test_impl)

def _app_variant(build_type, debuggable):
    return {
        "application_id": "com.example.gitapp",
        "build_config_fields": {},
        "build_type": build_type,
        "bundle": {},
        "compile": "cp_app",
        "debuggable": debuggable,
        "flavors": [],
        "manifest_placeholders": {},
        "min_sdk": 24,
        "minify": False,
        "namespace": "com.example.gitapp",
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
        "runtime": "cp_app",
        "sources": {
            "assets": [],
            "jni_libs": [],
            "kotlin": [],
            "java": [],
            "manifests": ["app:_ag_AndroidManifest.xml"],
            "res": [],
        },
        "target_sdk": 36,
    }

def _plugin_variant():
    return {
        "build_config_fields": {},
        "build_type": "debug",
        "compile": "empty",
        "debuggable": True,
        "flavors": [],
        "manifest_placeholders": {},
        "min_sdk": 24,
        "namespace": "com.example.gitplugin",
        "res_values": {},
        "runtime": "empty",
        "sources": {
            "assets": ["pub:git/mono-1111/pkgs/git_plugin/android/assets"],
            "jni_libs": [],
            "kotlin": [],
            "java": ["pub:git/mono-1111/pkgs/git_plugin/android/src/main/java"],
            "manifests": ["pub:git/mono-1111/pkgs/git_plugin/android/src/main/AndroidManifest.xml"],
            "res": [],
        },
        "target_sdk": 36,
    }

_INFO = {
    "app_dir": "flutter/tests",
    "exe": "",
    "host_os": "linux",
    "model_label": "//flutter/tests:android_model.json",
    "ndk_host": "linux-x86_64",
    "pin_command": "bazel run //:android_pin",
}

def _declare_stubs():
    write_file(
        name = "_ag_manifest_stub",
        out = "_ag_AndroidManifest.xml",
        content = ['<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="com.example.gitapp"/>', ""],
    )
    write_file(
        name = "_ag_sdk/platforms/android-36/android.jar",
        out = "_ag_android.jar",
        content = [""],
    )
    write_file(
        name = "_ag_ext_r_jar",
        out = "_ag_ext_r.jar",
        content = [""],
    )
    java_import(
        name = "_ag_android_jar_android-36",
        jars = [":_ag_sdk/platforms/android-36/android.jar"],
        neverlink = True,
        tags = ["manual"],
    )
    java_import(
        name = "_ag_ext_r",
        jars = [":_ag_ext_r_jar"],
        neverlink = True,
        tags = ["manual"],
    )
    java_import(
        name = "_ag_tool_lib",
        jars = [":_ag_ext_r_jar"],
        tags = ["manual"],
    )
    java_import(
        name = "_ag_p_git_plugin__debug",
        jars = [":_ag_ext_r_jar"],
        tags = ["manual"],
    )
    write_file(
        name = "_ag_git_asset_stub",
        out = "pub/git/mono-1111/pkgs/git_plugin/android/assets/hello.txt",
        content = ["hi"],
    )
    for suffix in ("_r", "_symbols", "_manifest", "_native", "_assets", "_res", "_res_files", "_consumer_rules", "_profiles", "_dex_m24d"):
        native.filegroup(
            name = "_ag_p_git_plugin__debug" + suffix,
            srcs = [":_ag_git_asset_stub"] if suffix == "_assets" else [],
            tags = ["manual"],
        )
    native.filegroup(
        name = "_ag_boot_android-36",
        srcs = [":_ag_sdk/platforms/android-36/android.jar"],
        tags = ["manual"],
    )
    native.filegroup(
        name = "_ag_pin_inputs",
        srcs = [],
        tags = ["manual"],
    )
    native.filegroup(
        name = "_ag_pin_optional_inputs",
        srcs = [],
        tags = ["manual"],
    )
    native.filegroup(
        name = "_ag_pin_workspace_inputs",
        srcs = [],
        tags = ["manual"],
    )
    for tool_name in ("_ag_tool", "_ag_tool_once", "_ag_aapt2", "_ag_llvm_strip"):
        _stub_exec(name = tool_name, tags = ["manual"])

def android_model_git_test_suite(name):
    """Declares Starlark unit and analysis tests for `pub:git/` Android plugins.

    Args:
      name: Name of the generated `test_suite` target.
    """
    _declare_stubs()
    model = {
        "android_plugins": [
            "git_plugin 1.0.0 " + _GIT_SHA,
            "hosted_plugin 2.0.0",
        ],
        "artifacts": {},
        "classpaths": {
            "cp_app": ["project::git_plugin@debug"],
            "empty": [],
        },
        "generated_sources": {},
        "inputs": {},
        "projects": {
            ":app": {
                "build_features": {"buildConfig": True},
                "build_types": [{"crunch_pngs": False, "name": "debug"}],
                "build_tools": "36.0.0",
                "compile_sdk": "android-36",
                "dir": "app:",
                "gradle_plugins": [],
                "ndk_version": "28.2.13676358",
                "type": "application",
                "variants": {"debug": _app_variant("debug", True)},
            },
            ":git_plugin": {
                "build_features": {},
                "build_types": [{"crunch_pngs": False, "name": "debug"}],
                "build_tools": "36.0.0",
                "compile_sdk": "android-36",
                "dir": "pub:git/mono-1111/pkgs/git_plugin/android",
                "gradle_plugins": [],
                "type": "library",
                "variants": {"debug": _plugin_variant()},
            },
        },
        "pub_packages": {
            "git_plugin-1.0.0": {
                "checkout": "mono-1111",
                "path": "pkgs/git_plugin",
                "resolved_ref": _GIT_SHA,
                "url": "https://example.com/mono.git",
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

    android_model_app(
        name = "_ag_app",
        model = model,
        info = _INFO,
        hub = ":_ag_",
        variant = "debug",
        tags = ["manual"],
    )

    write_file(
        name = "_ag_plugin_list_stub",
        out = "_ag_plugin_list.txt",
        content = ["git_plugin 1.0.0 " + _GIT_SHA, "hosted_plugin 2.0.0", ""],
    )
    rdf_pin_check(
        name = "_ag_direct_pin_check",
        check_plugins = True,
        plugins = model["android_plugins"],
        packages = [
            "git_plugin 1.0.0 " + _GIT_SHA,
            "hosted_plugin 2.0.0",
            "dart_only 0.1.0",
        ],
        records_packages = True,
        plugin_list = ":_ag_plugin_list_stub",
        model = _INFO["model_label"],
        pin_command = _INFO["pin_command"],
        tool = ":_ag_tool_once",
        tags = ["manual"],
    )

    small_unittest_suite(name + "_unit", _model_path_git_test)
    _pin_check_git_commit_test(
        name = name + "_pin_check",
        size = "small",
        target_under_test = ":_ag_direct_pin_check",
    )
    _assets_git_root_test(
        name = name + "_assets_root",
        size = "small",
        target_under_test = ":_ag_app_assets",
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_pin_check",
            ":" + name + "_assets_root",
        ],
    )
