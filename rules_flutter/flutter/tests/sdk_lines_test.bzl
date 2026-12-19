"""Unit tests of how a Flutter version selects its release line's behaviour."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:sdk_lines.bzl", "FLUTTER_SDK_LINES", "flutter_sdk_line_name")
load("//flutter/private:versions.bzl", "FLUTTER_VERSIONS")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _line_name_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "3.47", flutter_sdk_line_name("3.47.7"), "a stock patch")
    asserts.equals(env, "3.47", flutter_sdk_line_name("3.47.70"), "a custom release of the line")
    asserts.equals(env, "3.50", flutter_sdk_line_name("3.50.1"), "a stock patch")
    asserts.equals(env, "3.50", flutter_sdk_line_name("3.50.10"), "a custom release of the line")
    asserts.equals(env, "3.47", flutter_sdk_line_name("3.48.0-1.0.pre"), "a version between two lines takes the older")
    asserts.equals(env, "3.50", flutter_sdk_line_name("3.53.0"), "a version above the newest line takes the newest")
    asserts.equals(env, "3.44", flutter_sdk_line_name("3.44.8"), "a stock patch")
    asserts.equals(env, "3.44", flutter_sdk_line_name("3.45.0-1.0.pre"), "a version between two lines takes the older")
    asserts.equals(env, "3.44", flutter_sdk_line_name("3.41.7"), "a version below the oldest line takes the oldest")
    asserts.equals(env, "3.50", flutter_sdk_line_name("3.100.0"), "minors compare as numbers")
    return unittest.end(env)

_line_name_test = unittest.make(_line_name_test_impl)

def _app_build_defines_test_impl(ctx):
    env = unittest.begin(ctx)

    # `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER` came in Flutter 3.47 (`kAppBuildName`, `appBuildName`).
    asserts.false(env, FLUTTER_SDK_LINES["3.44"].app_build_defines, "3.44 passes no version defines")
    asserts.true(env, FLUTTER_SDK_LINES["3.47"].app_build_defines, "3.47 passes them")
    asserts.true(env, FLUTTER_SDK_LINES["3.50"].app_build_defines, "3.50 passes them")
    return unittest.end(env)

_app_build_defines_test = unittest.make(_app_build_defines_test_impl)

def _every_listed_version_has_its_line_test_impl(ctx):
    env = unittest.begin(ctx)
    for version in FLUTTER_VERSIONS:
        line = ".".join(version.split(".")[:2])
        asserts.true(env, line in FLUTTER_SDK_LINES, "Flutter %s is listed and its line %s is not" % (version, line))
    return unittest.end(env)

_every_listed_version_has_its_line_test = unittest.make(_every_listed_version_has_its_line_test_impl)

def _test_snapshot_flag_form_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "four_files", FLUTTER_SDK_LINES["3.44"].test_snapshot_flag_form, "3.44 requires four-file snapshot flags")
    asserts.equals(env, "two_files", FLUTTER_SDK_LINES["3.47"].test_snapshot_flag_form, "3.47 requires two-file snapshot flags")
    asserts.equals(env, "two_files", FLUTTER_SDK_LINES["3.50"].test_snapshot_flag_form, "3.50 requires two-file snapshot flags")
    for name, line in FLUTTER_SDK_LINES.items():
        asserts.true(
            env,
            line.test_snapshot_flag_form in ("two_files", "four_files"),
            "line %s has unexpected test_snapshot_flag_form %r" % (name, line.test_snapshot_flag_form),
        )
    return unittest.end(env)

_test_snapshot_flag_form_test = unittest.make(_test_snapshot_flag_form_test_impl)

def sdk_lines_test_suite(name):
    """Defines the unit tests of `sdk_lines.bzl`.

    Args:
      name: The test_suite target name.
    """
    small_unittest_suite(
        name,
        _line_name_test,
        _every_listed_version_has_its_line_test,
        _app_build_defines_test,
        _test_snapshot_flag_form_test,
    )
