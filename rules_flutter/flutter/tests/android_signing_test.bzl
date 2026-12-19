"""Unit and analysis tests for `flutter_android_app(signing = ...)` and the debug-signing note (#557)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_java//java:defs.bzl", "java_import")
load("//flutter/private/android_model:targets.bzl", "android_model_app", "debug_signing_note")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _debug_signing_note_test_impl(ctx):
    env = unittest.begin(ctx)

    # Debuggable variants (`debug` and stock `profile`) never emit the note.
    asserts.equals(
        env,
        None,
        debug_signing_note("//:app", "debug", {"debuggable": True, "signing": {"name": "debug"}}, "auto"),
    )
    asserts.equals(
        env,
        None,
        debug_signing_note("//:app_profile", "profile", {"build_type": "profile", "debuggable": True, "signing": {"name": "debug"}}, "auto"),
    )

    # Non-debuggable variant signed with the debug key in `auto` mode emits one short line.
    note = debug_signing_note("//:app_release", "release", {"build_type": "release", "debuggable": False, "signing": {"name": "debug"}}, "auto")
    asserts.true(env, note != None, "expected note for debug-signed release in auto mode")
    asserts.equals(env, 1, len(note.splitlines()), "expected one line, got: %r" % note)
    for needle in ("//:app_release", "`release`", "debug key", "refuse", 'signing = "external"'):
        asserts.true(env, needle in note, "note %r missing %r" % (note, needle))

    # Non-debuggable `profile` variant with debug signing in `auto` mode also emits the note.
    prof_note = debug_signing_note("//:app_profile", "profile", {"build_type": "profile", "debuggable": False, "signing": {"name": "debug"}}, "auto")
    asserts.true(env, prof_note != None and "`profile`" in prof_note)

    # Explicit `signing = "debug"` or `"external"` suppresses the note.
    asserts.equals(
        env,
        None,
        debug_signing_note("//:app_release", "release", {"debuggable": False, "signing": {"name": "debug"}}, "debug"),
    )
    asserts.equals(
        env,
        None,
        debug_signing_note("//:app_release", "release", {"debuggable": False, "signing": {"name": "debug"}}, "external"),
    )

    # `release` or missing signing configuration in `auto` mode does not warn.
    asserts.equals(
        env,
        None,
        debug_signing_note("//:app_release", "release", {"debuggable": False, "signing": {"name": "release"}}, "auto"),
    )
    asserts.equals(
        env,
        None,
        debug_signing_note("//:app_release", "release", {"debuggable": False}, "auto"),
    )

    # Flavors with different signing configurations behave per variant.
    asserts.true(
        env,
        debug_signing_note("//:app_dev", "devRelease", {"debuggable": False, "signing": {"name": "debug"}}, "auto") != None,
    )
    asserts.equals(
        env,
        None,
        debug_signing_note("//:app_prod", "prodRelease", {"debuggable": False, "signing": {"name": "release"}}, "auto"),
    )
    return unittest.end(env)

_debug_signing_note_test = unittest.make(_debug_signing_note_test_impl)

def _stub_exec_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(out, "", is_executable = True)
    return [DefaultInfo(executable = out, files = depset([out]))]

_stub_exec = rule(
    implementation = _stub_exec_impl,
    executable = True,
)

def _variant(build_type, debuggable, signing_block = None, flavors = []):
    out = {
        "application_id": "com.example.signing",
        "build_config_fields": {},
        "build_type": build_type,
        "bundle": {},
        "compile": "empty",
        "debuggable": debuggable,
        "flavors": [{"dimension": "env", "name": f} for f in flavors],
        "manifest_placeholders": {},
        "min_sdk": 24,
        "minify": False,
        "namespace": "com.example.signing",
        "ndk_abi_filters": ["arm64-v8a", "x86_64"],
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
            "assets": [],
            "java": [],
            "jni_libs": [],
            "kotlin": [],
            "manifests": ["app:_as_AndroidManifest.xml"],
            "res": [],
        },
        "target_sdk": 36,
    }
    if signing_block != None:
        out["signing"] = signing_block
    return out

def _model():
    return {
        "artifacts": {},
        "classpaths": {"empty": []},
        "generated_sources": {},
        "inputs": {},
        "proguard_texts": {},
        "projects": {
            ":app": {
                "build_features": {"buildConfig": True},
                "build_types": [
                    {"crunch_pngs": False, "name": "debug"},
                    {"crunch_pngs": False, "name": "profile"},
                    {"crunch_pngs": False, "name": "release"},
                ],
                "build_tools": "36.0.0",
                "compile_sdk": "android-36",
                "dir": "app:",
                "gradle_plugins": [],
                "ndk_version": "28.2.13676358",
                "type": "application",
                "variants": {
                    "debug": _variant("debug", True, {"name": "debug"}),
                    "profile": _variant("profile", True, {"name": "debug"}),
                    "release": _variant("release", False, {"name": "debug"}),
                    "release_none": _variant("release", False, None),
                    "release_schemes": _variant("release", False, {"name": "release", "v1": False, "v2": True, "v3": True}),
                    "devRelease": _variant("release", False, {"name": "debug"}, flavors = ["dev"]),
                    "prodRelease": _variant("release", False, {"name": "release"}, flavors = ["prod"]),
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
        name = "_as_manifest_stub",
        out = "_as_AndroidManifest.xml",
        content = ['<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="com.example.signing"/>', ""],
        tags = ["manual"],
    )
    write_file(
        name = "_as_sdk/platforms/android-36/android.jar",
        out = "_as_android.jar",
        content = [""],
        tags = ["manual"],
    )
    write_file(
        name = "_as_ext_r_jar",
        out = "_as_ext_r.jar",
        content = [""],
        tags = ["manual"],
    )
    java_import(
        name = "_as_android_jar_android-36",
        jars = [":_as_sdk/platforms/android-36/android.jar"],
        neverlink = True,
        tags = ["manual"],
    )
    java_import(
        name = "_as_ext_r",
        jars = [":_as_ext_r_jar"],
        neverlink = True,
        tags = ["manual"],
    )
    java_import(
        name = "_as_tool_lib",
        jars = [":_as_ext_r_jar"],
        tags = ["manual"],
    )
    native.filegroup(
        name = "_as_boot_android-36",
        srcs = [":_as_sdk/platforms/android-36/android.jar"],
        tags = ["manual"],
    )
    native.filegroup(
        name = "_as_pin_inputs",
        srcs = [],
        tags = ["manual"],
    )
    for tool_name in ("_as_tool", "_as_tool_once", "_as_aapt2", "_as_llvm_strip"):
        _stub_exec(name = tool_name, tags = ["manual"])

def _unsigned_apk_test_impl(ctx):
    env = analysistest.begin(ctx)
    files = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    asserts.equals(env, 1, len(files))
    asserts.true(env, files[0].basename.endswith("-unsigned.apk"), "expected unsigned APK, got %s" % files[0].basename)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "RdfApk"]
    asserts.equals(env, 1, len(actions))
    asserts.true(env, "--unsigned" in actions[0].argv, "expected --unsigned in %s" % actions[0].argv)
    return analysistest.end(env)

_unsigned_apk_test = analysistest.make(_unsigned_apk_test_impl)

def _signed_apk_test_impl(ctx):
    env = analysistest.begin(ctx)
    files = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    asserts.equals(env, 1, len(files))
    asserts.false(env, files[0].basename.endswith("-unsigned.apk"), "expected signed APK, got %s" % files[0].basename)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "RdfApk"]
    asserts.equals(env, 1, len(actions))
    asserts.false(env, "--unsigned" in actions[0].argv, "unexpected --unsigned in %s" % actions[0].argv)
    return analysistest.end(env)

_signed_apk_test = analysistest.make(_signed_apk_test_impl)

def _unsigned_bundle_test_impl(ctx):
    env = analysistest.begin(ctx)
    files = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    asserts.equals(env, 1, len(files))
    asserts.true(env, files[0].basename.endswith("-unsigned.aab"), "expected unsigned AAB, got %s" % files[0].basename)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "RdfBundle"]
    asserts.equals(env, 1, len(actions))
    asserts.true(env, "--unsigned" in actions[0].argv, "expected --unsigned in %s" % actions[0].argv)
    return analysistest.end(env)

_unsigned_bundle_test = analysistest.make(_unsigned_bundle_test_impl)

def _signed_bundle_test_impl(ctx):
    env = analysistest.begin(ctx)
    files = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    asserts.equals(env, 1, len(files))
    asserts.false(env, files[0].basename.endswith("-unsigned.aab"), "expected signed AAB, got %s" % files[0].basename)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "RdfBundle"]
    asserts.equals(env, 1, len(actions))
    asserts.false(env, "--unsigned" in actions[0].argv, "unexpected --unsigned in %s" % actions[0].argv)
    return analysistest.end(env)

_signed_bundle_test = analysistest.make(_signed_bundle_test_impl)

def _sign_args_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "FileWrite"]
    asserts.equals(env, 1, len(actions))
    lines = actions[0].content.splitlines()
    for expected in ctx.attr.expected_lines:
        asserts.true(env, expected in lines, "expected %r in sign_args %s" % (expected, lines))
    for absent in ctx.attr.absent_lines:
        asserts.false(env, absent in lines, "unexpected %r in sign_args %s" % (absent, lines))
    return analysistest.end(env)

_sign_args_test = analysistest.make(
    _sign_args_test_impl,
    attrs = {
        "absent_lines": attr.string_list(),
        "expected_lines": attr.string_list(),
    },
)

def _install_target_test_impl(ctx):
    env = analysistest.begin(ctx)
    files = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    asserts.true(env, len(files) > 0, "expected _install executable output")
    return analysistest.end(env)

_install_target_test = analysistest.make(_install_target_test_impl)

def android_signing_test_suite(name):
    """Declares unit and analysis tests for `flutter_android_app(signing = ...)`.

    Args:
      name: The test_suite target name.
    """
    small_unittest_suite(name + "_unit", _debug_signing_note_test)
    _declare_hub_stubs()
    model = _model()
    hub = ":_as_"

    # 1. Pin without key.properties ("debug") + signing = "external" + split_per_abi = True.
    android_model_app(
        name = "_as_ext_from_debug",
        model = model,
        info = _INFO,
        hub = hub,
        variant = "release",
        signing = "external",
        split_per_abi = True,
        tags = ["manual"],
    )

    # 2. Pin with no signing block at all + signing = "external".
    android_model_app(
        name = "_as_ext_no_signing",
        model = model,
        info = _INFO,
        hub = hub,
        variant = "release_none",
        signing = "external",
        tags = ["manual"],
    )

    # 3. Pin with explicit schemes + signing = "external".
    android_model_app(
        name = "_as_ext_schemes",
        model = model,
        info = _INFO,
        hub = hub,
        variant = "release_schemes",
        signing = "external",
        tags = ["manual"],
    )

    # 4. Profile variant + signing = "external".
    android_model_app(
        name = "_as_ext_profile",
        model = model,
        info = _INFO,
        hub = hub,
        variant = "profile",
        signing = "external",
        tags = ["manual"],
    )

    # 5. Release variant ("release" signing) + signing = "debug" -> signed here with debug key + _install.
    android_model_app(
        name = "_as_forced_debug",
        model = model,
        info = _INFO,
        hub = hub,
        variant = "release_schemes",
        signing = "debug",
        tags = ["manual"],
    )

    # 6. Auto mode (default) on debug-signed release preserves template behavior (signed with debug key).
    android_model_app(
        name = "_as_auto_release",
        model = model,
        info = _INFO,
        hub = hub,
        variant = "release",
        tags = ["manual"],
    )

    # 7. Debug variant in auto mode (always build-signed, never emits the release note).
    android_model_app(
        name = "_as_debug",
        model = model,
        info = _INFO,
        hub = hub,
        variant = "debug",
        tags = ["manual"],
    )

    # 8. Flavors with different signing configurations in auto mode.
    android_model_app(
        name = "_as_dev_release",
        model = model,
        info = _INFO,
        hub = hub,
        variant = "devRelease",
        tags = ["manual"],
    )
    android_model_app(
        name = "_as_prod_release",
        model = model,
        info = _INFO,
        hub = hub,
        variant = "prodRelease",
        tags = ["manual"],
    )

    tests = [":" + name + "_unit"]

    for suffix, target in (
        ("ext_from_debug_apk", ":_as_ext_from_debug_apk"),
        ("ext_from_debug_arm64_apk", ":_as_ext_from_debug_apk_arm64_v8a"),
        ("ext_no_signing_apk", ":_as_ext_no_signing_apk"),
        ("ext_schemes_apk", ":_as_ext_schemes_apk"),
        ("ext_profile_apk", ":_as_ext_profile_apk"),
        ("prod_release_apk", ":_as_prod_release_apk"),
    ):
        _unsigned_apk_test(name = name + "_" + suffix, size = "small", target_under_test = target)
        tests.append(":" + name + "_" + suffix)

    for suffix, target in (
        ("debug_apk", ":_as_debug_apk"),
        ("forced_debug_apk", ":_as_forced_debug_apk"),
        ("auto_release_apk", ":_as_auto_release_apk"),
        ("dev_release_apk", ":_as_dev_release_apk"),
    ):
        _signed_apk_test(name = name + "_" + suffix, size = "small", target_under_test = target)
        tests.append(":" + name + "_" + suffix)

    for suffix, target in (
        ("ext_from_debug_bundle", ":_as_ext_from_debug_bundle"),
        ("ext_no_signing_bundle", ":_as_ext_no_signing_bundle"),
        ("ext_profile_bundle", ":_as_ext_profile_bundle"),
    ):
        _unsigned_bundle_test(name = name + "_" + suffix, size = "small", target_under_test = target)
        tests.append(":" + name + "_" + suffix)

    for suffix, target in (
        ("forced_debug_bundle", ":_as_forced_debug_bundle"),
        ("auto_release_bundle", ":_as_auto_release_bundle"),
    ):
        _signed_bundle_test(name = name + "_" + suffix, size = "small", target_under_test = target)
        tests.append(":" + name + "_" + suffix)

    _sign_args_test(
        name = name + "_ext_from_debug_sign_args",
        size = "small",
        target_under_test = ":_as_ext_from_debug_sign_args",
        expected_lines = ["--config", "release", "--min-sdk", "24", "--apk"],
        absent_lines = ["debug", "--v1", "--v2", "--v3"],
    )
    tests.append(":" + name + "_ext_from_debug_sign_args")

    _sign_args_test(
        name = name + "_ext_from_debug_bundle_sign_args",
        size = "small",
        target_under_test = ":_as_ext_from_debug_bundle_sign_args",
        expected_lines = ["--config", "release", "--bundle"],
        absent_lines = ["debug"],
    )
    tests.append(":" + name + "_ext_from_debug_bundle_sign_args")

    _sign_args_test(
        name = name + "_ext_no_signing_sign_args",
        size = "small",
        target_under_test = ":_as_ext_no_signing_sign_args",
        expected_lines = ["--config", "release", "--apk"],
        absent_lines = ["--v1", "--v2", "--v3"],
    )
    tests.append(":" + name + "_ext_no_signing_sign_args")

    _sign_args_test(
        name = name + "_ext_schemes_sign_args",
        size = "small",
        target_under_test = ":_as_ext_schemes_sign_args",
        expected_lines = ["--config", "release", "--v1", "false", "--v2", "true", "--v3", "true"],
    )
    tests.append(":" + name + "_ext_schemes_sign_args")

    _install_target_test(
        name = name + "_forced_debug_install",
        size = "small",
        target_under_test = ":_as_forced_debug_install",
    )
    tests.append(":" + name + "_forced_debug_install")

    native.test_suite(
        name = name,
        tests = tests,
    )
