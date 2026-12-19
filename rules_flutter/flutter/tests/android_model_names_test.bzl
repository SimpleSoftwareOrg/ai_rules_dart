"""Unit tests of the tested range of Android Gradle plugin versions."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private/android_model:names.bzl", "AGP_TESTED", "agp_at_least", "agp_tested", "agp_tested_text")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _agp_tested_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "8.11.1", AGP_TESTED[0][0], "plugin 8: the version e2e/android_agp8 builds an app with")
    asserts.equals(env, " and ".join([lo if lo == hi else lo + " to " + hi for lo, hi in AGP_TESTED]), agp_tested_text())
    for lo, hi in AGP_TESTED:
        asserts.true(env, agp_tested(lo), "the first tested version of a range")
        asserts.true(env, agp_tested(hi), "the last tested version of a range")
    asserts.true(env, agp_tested("9.2.1"), "a version between the two")
    asserts.false(env, agp_tested("8.11.0"), "a version below the range")
    asserts.false(env, agp_tested("8.12.0"), "a plugin 8 version above the only one tested")
    asserts.false(env, agp_tested("8.13.1"), "a version between two ranges")
    asserts.false(env, agp_tested("9.10.0"), "a version above the range, compared as numbers and not as text")
    asserts.false(env, agp_tested("10.0.0-alpha01"), "a preview of a later version")
    return unittest.end(env)

def _agp_at_least_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(env, agp_at_least("9.3.1", 9, 3), "9.3.1 >= 9.3")
    asserts.true(env, agp_at_least("9.3.0", 9, 3), "9.3.0 >= 9.3")
    asserts.true(env, agp_at_least("9.3.0-alpha01", 9, 3), "9.3.0-alpha01 >= 9.3")
    asserts.true(env, agp_at_least("9.10.0", 9, 3), "9.10.0 >= 9.3 numerically")
    asserts.true(env, agp_at_least("10.0.0", 9, 3), "10.0.0 >= 9.3")
    asserts.false(env, agp_at_least("9.2.9", 9, 3), "9.2.9 < 9.3")
    asserts.false(env, agp_at_least("9.1.1", 9, 3), "9.1.1 < 9.3")
    asserts.false(env, agp_at_least("8.11.1", 9, 3), "8.11.1 < 9.3")
    asserts.false(env, agp_at_least("", 9, 3), "empty < 9.3")
    return unittest.end(env)

_agp_tested_test = unittest.make(_agp_tested_test_impl)
_agp_at_least_test = unittest.make(_agp_at_least_test_impl)

def android_model_names_test_suite(name):
    """Defines the unit tests of `names.bzl`.

    Args:
      name: The test_suite target name.
    """
    small_unittest_suite(name, _agp_tested_test, _agp_at_least_test)
