"""Unit tests for `engine_artifacts_repo.bzl` missing-attribute errors."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:engine_artifacts_repo.bzl", "validate_engine_artifacts_download_attrs")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _attrs(
        flutter_version = "3.47.7",
        engine_revision = "0123456789abcdef0123456789abcdef01234567",
        platform = "linux-x64",
        dart_sdk_sha256 = "a" * 64,
        host_tools_sha256 = "b" * 64,
        patched_sdk_sha256 = "c" * 64):
    return struct(
        flutter_version = flutter_version,
        engine_revision = engine_revision,
        platform = platform,
        dart_sdk_sha256 = dart_sdk_sha256,
        host_tools_sha256 = host_tools_sha256,
        patched_sdk_sha256 = patched_sdk_sha256,
    )

def _valid_download_attrs_test_impl(ctx):
    """Complete download attributes pass validation."""
    env = unittest.begin(ctx)
    res = validate_engine_artifacts_download_attrs(_attrs())
    asserts.true(env, res.ok, res.error)
    asserts.equals(env, "", res.error)
    return unittest.end(env)

def _missing_flutter_version_test_impl(ctx):
    """Omitting `flutter_version` without `local_path` fails clearly."""
    env = unittest.begin(ctx)
    res = validate_engine_artifacts_download_attrs(_attrs(flutter_version = ""))
    asserts.false(env, res.ok)
    asserts.true(env, "flutter_version" in res.error, res.error)
    return unittest.end(env)

def _missing_engine_revision_test_impl(ctx):
    """Omitting `engine_revision` fails clearly instead of reading `versions.bzl`."""
    env = unittest.begin(ctx)
    res = validate_engine_artifacts_download_attrs(_attrs(engine_revision = ""))
    asserts.false(env, res.ok)
    asserts.true(env, "engine_revision" in res.error, res.error)
    asserts.true(env, "flutter_register_toolchains" in res.error, res.error)
    return unittest.end(env)

def _missing_checksums_test_impl(ctx):
    """Omitting any `*_sha256` checksum fails clearly naming the attribute and archive."""
    env = unittest.begin(ctx)
    cases = [
        ("dart_sdk_sha256", "dart-sdk-linux-x64.zip", _attrs(dart_sdk_sha256 = "")),
        ("host_tools_sha256", "linux-x64/artifacts.zip", _attrs(host_tools_sha256 = "")),
        ("patched_sdk_sha256", "flutter_patched_sdk.zip", _attrs(patched_sdk_sha256 = "")),
    ]
    for attr_name, archive_name, attrs in cases:
        res = validate_engine_artifacts_download_attrs(attrs)
        asserts.false(env, res.ok, attr_name)
        asserts.true(env, attr_name in res.error, res.error)
        asserts.true(env, archive_name in res.error, res.error)
        asserts.true(env, "flutter_register_toolchains" in res.error, res.error)
    return unittest.end(env)

_valid_download_attrs_test = unittest.make(_valid_download_attrs_test_impl)
_missing_flutter_version_test = unittest.make(_missing_flutter_version_test_impl)
_missing_engine_revision_test = unittest.make(_missing_engine_revision_test_impl)
_missing_checksums_test = unittest.make(_missing_checksums_test_impl)

def engine_artifacts_repo_test_suite(name):
    """Declares the `engine_artifacts_repo` unit tests.

    Args:
        name: The `test_suite` target name.
    """
    small_unittest_suite(
        name,
        _valid_download_attrs_test,
        _missing_flutter_version_test,
        _missing_engine_revision_test,
        _missing_checksums_test,
    )
