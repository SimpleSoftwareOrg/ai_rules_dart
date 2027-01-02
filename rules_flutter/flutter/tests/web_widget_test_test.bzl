"""Analysis tests: what a `flutter_web_test` refuses. `e2e/integration_web` runs the tests that it builds."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:flutter_web_test.bzl", "flutter_web_test")

visibility(["//flutter/tests/..."])

_PROFILE = str(Label("//flutter:profile"))
_DBG = {"//command_line_option:compilation_mode": "dbg", _PROFILE: False}
_OPT = {"//command_line_option:compilation_mode": "opt", _PROFILE: False}

def _not_debug_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "flutter_web_test compiles web modules, which only a debug build has")
    return analysistest.end(env)

_release_test = analysistest.make(_not_debug_impl, expect_failure = True, config_settings = _OPT)
_profile_test = analysistest.make(_not_debug_impl, expect_failure = True, config_settings = _OPT | {_PROFILE: True})

def _no_flutter_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "flutter_web_test needs package:flutter_test. Add `@<hub>//:flutter_test` to deps.")
    return analysistest.end(env)

_no_flutter_test_test = analysistest.make(_no_flutter_test_impl, expect_failure = True, config_settings = _DBG)

def web_widget_test_test_suite(name):
    """Registers the target and the tests.

    Args:
        name: The test suite's name.
    """
    flutter_web_test(
        name = "_wwt_bare",
        package_name = "web_fixture",
        main = "lib/web_fixture_main.dart",
        deps = ["//flutter/tests/registrant_twin_fixture/app"],
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
    )
    tests = []
    for suffix, rule in [
        ("release", _release_test),
        ("profile", _profile_test),
        ("no_flutter_test", _no_flutter_test_test),
    ]:
        rule(name = "%s_%s" % (name, suffix), target_under_test = "_wwt_bare")
        tests.append("%s_%s" % (name, suffix))
    native.test_suite(name = name, tests = tests)
