"""Analysis and unit tests for `//flutter:android_emulator_snapshot` and snapshot wiring."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:android.bzl", "flutter_drive_test")
load(
    "//flutter:ios.bzl",
    "flutter_ios_simulator_debug_app",
    ios_flutter_drive_test = "flutter_drive_test",
)
load("//flutter/private:android_emulator_snapshot.bzl", "ANDROID_SNAPSHOT_EXECUTION_REQUIREMENTS")
load("//flutter/private:flutter_integration_test_android.bzl", "android_integration_test_rule")
load("//flutter/private/android_model:rules.bzl", "RdfApkInfo")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

_SNAPSHOT_FLAG = str(Label("//flutter:android_emulator_snapshot"))
_SNAPSHOT_OFF = {_SNAPSHOT_FLAG: False}
_SNAPSHOT_ON = {_SNAPSHOT_FLAG: True}
_IOS_SNAPSHOT_ON = {
    "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
    _SNAPSHOT_FLAG: True,
}

def _apk_stub_impl(ctx):
    apk = ctx.actions.declare_file(ctx.label.name + ".apk")
    ctx.actions.write(apk, "")
    return [
        DefaultInfo(files = depset([apk])),
        RdfApkInfo(apk = apk, application_id = "com.example.snapstub"),
    ]

_apk_stub = rule(
    implementation = _apk_stub_impl,
    doc = "Minimal APK provider stub for Android integration and drive test analysis.",
)

def _ipa_stub_impl(ctx):
    ipa = ctx.actions.declare_file(ctx.label.name + ".ipa")
    ctx.actions.write(ipa, "")
    return [DefaultInfo(files = depset([ipa]))]

_ipa_stub = rule(
    implementation = _ipa_stub_impl,
    doc = "Minimal .ipa stub for iOS drive test analysis.",
)

def _driver_stub_impl(ctx):
    exe = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(exe, "", is_executable = True)
    return [DefaultInfo(executable = exe)]

_driver_stub = rule(
    implementation = _driver_stub_impl,
    executable = True,
    doc = "Minimal executable driver stub.",
)

def _exec_reqs_unit_test_impl(ctx):
    env = unittest.begin(ctx)
    for key in ("no-cache", "no-remote", "no-sandbox", "local"):
        asserts.equals(
            env,
            "1",
            ANDROID_SNAPSHOT_EXECUTION_REQUIREMENTS.get(key),
            "AndroidEmulatorSnapshot lacks `%s`: %s" % (key, ANDROID_SNAPSHOT_EXECUTION_REQUIREMENTS),
        )
    return unittest.end(env)

_exec_reqs_unit_test = unittest.make(_exec_reqs_unit_test_impl)

def _snapshot_rule_test_impl(ctx):
    """Checks the snapshot rule action wiring and directory output."""
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "AndroidEmulatorSnapshot"]
    asserts.equals(env, 1, len(actions), "expected one AndroidEmulatorSnapshot action")
    if actions:
        action = actions[0]
        asserts.true(env, "--emulator" in action.argv, "missing --emulator in %s" % action.argv)
        asserts.true(env, "--adb" in action.argv, "missing --adb in %s" % action.argv)
        asserts.true(env, "--out" in action.argv, "missing --out in %s" % action.argv)
        outputs = action.outputs.to_list()
        asserts.equals(env, 1, len(outputs))
        if outputs:
            asserts.true(env, outputs[0].is_directory, "snapshot output must be a directory")
    return analysistest.end(env)

_snapshot_rule_test = analysistest.make(_snapshot_rule_test_impl)

def _integration_snapshot_off_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    environment = target[RunEnvironmentInfo].environment
    asserts.false(
        env,
        "FLUTTER_INTEGRATION_TEST_ANDROID_SNAPSHOT" in environment,
        "unexpected snapshot env when flag is false: %s" % environment,
    )
    runfile_paths = [f.short_path for f in target[DefaultInfo].default_runfiles.files.to_list()]
    asserts.false(
        env,
        any([p.endswith("/android_emulator_snapshot") for p in runfile_paths]),
        "unexpected snapshot directory in runfiles when flag is false",
    )
    return analysistest.end(env)

def _integration_snapshot_on_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    environment = target[RunEnvironmentInfo].environment
    asserts.true(
        env,
        "FLUTTER_INTEGRATION_TEST_ANDROID_SNAPSHOT" in environment,
        "missing FLUTTER_INTEGRATION_TEST_ANDROID_SNAPSHOT when flag is true",
    )
    asserts.true(
        env,
        environment["FLUTTER_INTEGRATION_TEST_ANDROID_SNAPSHOT"].endswith("android_emulator_snapshot"),
        "unexpected snapshot rlocation: %s" % environment["FLUTTER_INTEGRATION_TEST_ANDROID_SNAPSHOT"],
    )
    runfile_paths = [f.short_path for f in target[DefaultInfo].default_runfiles.files.to_list()]
    asserts.true(
        env,
        any([p.endswith("/android_emulator_snapshot") for p in runfile_paths]),
        "snapshot directory missing from runfiles when flag is true",
    )
    asserts.true(
        env,
        "no-sandbox" in target[testing.ExecutionInfo].requirements,
        "expected no-sandbox in ExecutionInfo",
    )
    return analysistest.end(env)

_integration_snapshot_off_test = analysistest.make(
    _integration_snapshot_off_test_impl,
    config_settings = _SNAPSHOT_OFF,
)
_integration_snapshot_on_test = analysistest.make(
    _integration_snapshot_on_test_impl,
    config_settings = _SNAPSHOT_ON,
)

def _drive_snapshot_off_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    environment = target[RunEnvironmentInfo].environment
    asserts.false(
        env,
        "FLUTTER_DRIVE_ANDROID_SNAPSHOT" in environment,
        "unexpected drive snapshot env when flag is false",
    )
    runfile_paths = [f.short_path for f in target[DefaultInfo].default_runfiles.files.to_list()]
    asserts.false(
        env,
        any([p.endswith("/android_emulator_snapshot") for p in runfile_paths]),
        "unexpected snapshot directory in drive runfiles when flag is false",
    )
    return analysistest.end(env)

def _drive_snapshot_on_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    environment = target[RunEnvironmentInfo].environment
    asserts.true(
        env,
        "FLUTTER_DRIVE_ANDROID_SNAPSHOT" in environment,
        "missing FLUTTER_DRIVE_ANDROID_SNAPSHOT when flag is true",
    )
    asserts.true(
        env,
        environment["FLUTTER_DRIVE_ANDROID_SNAPSHOT"].endswith("android_emulator_snapshot"),
        "unexpected drive snapshot rlocation: %s" % environment["FLUTTER_DRIVE_ANDROID_SNAPSHOT"],
    )
    runfile_paths = [f.short_path for f in target[DefaultInfo].default_runfiles.files.to_list()]
    asserts.true(
        env,
        any([p.endswith("/android_emulator_snapshot") for p in runfile_paths]),
        "snapshot directory missing from drive runfiles when flag is true",
    )
    asserts.true(
        env,
        "no-sandbox" in target[testing.ExecutionInfo].requirements,
        "expected no-sandbox in ExecutionInfo",
    )
    return analysistest.end(env)

def _ios_drive_snapshot_on_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    environment = target[RunEnvironmentInfo].environment
    asserts.false(
        env,
        "FLUTTER_DRIVE_ANDROID_SNAPSHOT" in environment,
        "iOS drive test must not set FLUTTER_DRIVE_ANDROID_SNAPSHOT",
    )
    runfile_paths = [f.short_path for f in target[DefaultInfo].default_runfiles.files.to_list()]
    asserts.false(
        env,
        any([p.endswith("/android_emulator_snapshot") for p in runfile_paths]),
        "iOS drive test must not carry Android snapshot in runfiles",
    )
    return analysistest.end(env)

_drive_snapshot_off_test = analysistest.make(
    _drive_snapshot_off_test_impl,
    config_settings = _SNAPSHOT_OFF,
)
_drive_snapshot_on_test = analysistest.make(
    _drive_snapshot_on_test_impl,
    config_settings = _SNAPSHOT_ON,
)
_ios_drive_snapshot_on_test = analysistest.make(
    _ios_drive_snapshot_on_test_impl,
    config_settings = _IOS_SNAPSHOT_ON,
)

def android_emulator_snapshot_test_suite(name):
    """Declares analysis and unit tests for `android_emulator_snapshot` and its flag wiring.

    Args:
        name: Name of the enclosing `test_suite` and prefix for fixtures.
    """
    _apk_stub(name = name + "_apk", tags = ["manual"])
    _ipa_stub(name = name + "_ipa", tags = ["manual"])
    _driver_stub(name = name + "_driver", tags = ["manual"])
    flutter_ios_simulator_debug_app(
        name = name + "_ios_sim",
        app = ":" + name + "_ipa",
        tags = ["manual"],
    )
    android_integration_test_rule(
        name = name + "_android_it",
        apk = ":" + name + "_apk",
        package_name = "snap_fixture",
        srcs = ["lib/language_version_main.dart"],
        platform = "android",
        deps = ["//flutter/tests/layering_integ_fixture/flutter_test_dep"],
        tags = ["manual"],
    )
    flutter_drive_test(
        name = name + "_android_drive",
        android_package = "com.example.snapstub",
        app = ":" + name + "_apk",
        driver = ":" + name + "_driver",
    )
    ios_flutter_drive_test(
        name = name + "_ios_drive",
        android_package = "com.example.snapstub",
        app = ":" + name + "_ios_sim",
        driver = ":" + name + "_driver",
    )

    small_unittest_suite(name + "_unit", _exec_reqs_unit_test)
    _snapshot_rule_test(
        name = name + "_rule",
        target_under_test = "//flutter/private:android_emulator_snapshot",
        size = "small",
    )
    _integration_snapshot_off_test(
        name = name + "_integ_off",
        target_under_test = ":" + name + "_android_it",
        size = "small",
    )
    _integration_snapshot_on_test(
        name = name + "_integ_on",
        target_under_test = ":" + name + "_android_it",
        size = "small",
    )
    _drive_snapshot_off_test(
        name = name + "_drive_off",
        target_under_test = ":" + name + "_android_drive",
        size = "small",
    )
    _drive_snapshot_on_test(
        name = name + "_drive_on",
        target_under_test = ":" + name + "_android_drive",
        size = "small",
    )
    _ios_drive_snapshot_on_test(
        name = name + "_ios_drive_on",
        target_under_test = ":" + name + "_ios_drive",
        size = "small",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_rule",
            ":" + name + "_integ_off",
            ":" + name + "_integ_on",
            ":" + name + "_drive_off",
            ":" + name + "_drive_on",
            ":" + name + "_ios_drive_on",
        ],
    )
