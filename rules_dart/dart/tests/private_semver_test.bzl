"""Unit tests for `//dart/private:semver.bzl` and its `//dart/pub/private:version.bzl` re-export."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//dart/private:semver.bzl", "parse_semver", "semver_gt")
load(
    "//dart/pub/private:version.bzl",
    _pub_parse_semver = "parse_semver",
    _pub_semver_gt = "semver_gt",
)
load(":small_suite.bzl", "small_unittest_suite")

visibility(["//dart/..."])

def _semver_ordering_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(env, semver_gt("3.14.2", "3.14.1"), "patch bump")
    asserts.true(env, semver_gt("3.14.0", "3.13.5"), "minor bump")
    asserts.true(env, semver_gt("4.0.0", "3.14.2"), "major bump")
    asserts.false(env, semver_gt("3.14.2", "3.14.2"), "equal versions")
    asserts.false(env, semver_gt("3.13.5", "3.14.0"), "lower version")
    asserts.true(env, semver_gt("3.14.0", "3.14.0-dev.1"), "stable beats prerelease")
    asserts.false(env, semver_gt("3.14.0-dev.1", "3.14.0"), "prerelease below stable")
    asserts.equals(env, parse_semver("3.14.0+build.1"), parse_semver("3.14.0"), "build metadata stripped")
    asserts.true(env, parse_semver("3.10.0") > parse_semver("3.9.0"), "numeric minor comparison")
    return unittest.end(env)

def _reexport_identity_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, parse_semver, _pub_parse_semver, "pub/private/version.bzl re-exports parse_semver")
    asserts.equals(env, semver_gt, _pub_semver_gt, "pub/private/version.bzl re-exports semver_gt")
    return unittest.end(env)

_semver_ordering_test = unittest.make(_semver_ordering_test_impl)
_reexport_identity_test = unittest.make(_reexport_identity_test_impl)

def private_semver_test_suite(name):
    """Registers unit tests for `//dart/private:semver.bzl`.

    Args:
      name: Aggregating `test_suite` target name.
    """
    small_unittest_suite(
        name,
        _semver_ordering_test,
        _reexport_identity_test,
    )
