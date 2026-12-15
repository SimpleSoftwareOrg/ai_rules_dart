"""Unit tests of the default level of the 16 KB page check (`page_size.bzl`)."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private/android_model:page_size.bzl", "page_size_level")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _default_level_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "error", page_size_level(None, "release", 35), "a release build that targets 35: Play refuses it")
    asserts.equals(env, "error", page_size_level(None, "release", 36), "a release build that targets 36")
    asserts.equals(env, "warn", page_size_level(None, "release", 34), "a release build below 35 (Android TV, XR)")
    asserts.equals(env, "warn", page_size_level(None, "release", 0), "a release build without a targetSdk in the pin")
    asserts.equals(env, "warn", page_size_level(None, "profile", 36), "a profile build")
    asserts.equals(env, "warn", page_size_level(None, "debug", 36), "a debug build")
    return unittest.end(env)

_default_level_test = unittest.make(_default_level_test_impl)

def _set_level_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, "warn", page_size_level("warn", "release", 36), "warn on a release build that targets 36: the way back")
    asserts.equals(env, "off", page_size_level("off", "release", 36), "off")
    asserts.equals(env, "error", page_size_level("error", "debug", 21), "error on any build")
    return unittest.end(env)

_set_level_test = unittest.make(_set_level_test_impl)

def android_page_size_test_suite(name):
    """Defines the unit tests of `page_size.bzl`.

    Args:
      name: The test_suite target name.
    """
    small_unittest_suite(name, _default_level_test, _set_level_test)
