"""Unit tests for repo_metadata across download-mode and reproducible repository rules."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:flutter_pub_hubs.bzl", "flutter_pub_hubs_impl")
load("//flutter/private:repo_metadata.bzl", "download_mode_metadata")
load("//flutter/private/android_model:maven_artifact.bzl", "maven_artifact_impl")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _fake_ctx(attr):
    """A repository context that records the `reproducible` flag it was given."""
    return struct(
        attr = attr,
        repo_metadata = lambda reproducible: struct(reproducible = reproducible),
    )

def _empty_local_path_test_impl(ctx):
    env = unittest.begin(ctx)
    metadata = download_mode_metadata(_fake_ctx(struct(local_path = "")))
    asserts.true(env, metadata.reproducible)
    return unittest.end(env)

def _local_path_test_impl(ctx):
    env = unittest.begin(ctx)
    metadata = download_mode_metadata(_fake_ctx(struct(local_path = "x")))
    asserts.false(env, metadata.reproducible)
    return unittest.end(env)

def _missing_attr_test_impl(ctx):
    env = unittest.begin(ctx)
    metadata = download_mode_metadata(_fake_ctx(struct()))
    asserts.true(env, metadata.reproducible)
    return unittest.end(env)

def _flutter_pub_hubs_reproducible_test_impl(ctx):
    env = unittest.begin(ctx)
    files = {}
    rctx = struct(
        attr = struct(hubs = {"deps": "deps"}, by_package = {"": "deps"}),
        file = lambda path, content: files.update({path: content}),
        repo_metadata = lambda reproducible: struct(reproducible = reproducible),
    )
    metadata = flutter_pub_hubs_impl(rctx)
    asserts.true(env, metadata != None and metadata.reproducible)
    asserts.true(env, "hubs.bzl" in files)
    asserts.true(env, "BUILD.bazel" in files)
    return unittest.end(env)

def _maven_artifact_reproducible_test_impl(ctx):
    env = unittest.begin(ctx)
    sha = "a" * 64
    for filename in ("foo-1.0.0.aar", "foo-1.0.0.jar"):
        files = {}
        rctx = struct(
            attr = struct(
                aar_classes = True,
                aar_libs = [],
                coordinate = "com.example:foo:1.0.0",
                executables = [],
                exports = [],
                extract = False,
                file = filename,
                local_file = "",
                sha256 = sha,
                urls = ["https://example.com/" + filename],
            ),
            download = lambda **_kwargs: struct(success = True, sha256 = sha),
            download_and_extract = lambda **_kwargs: struct(success = True, sha256 = sha),
            os = struct(environ = {}, name = "linux"),
            path = lambda _p: struct(exists = True),
            file = lambda path, content: files.update({path: content}),
            repo_metadata = lambda reproducible: struct(reproducible = reproducible),
        )
        metadata = maven_artifact_impl(rctx)
        asserts.true(env, metadata != None and metadata.reproducible, filename)
        asserts.true(env, "BUILD.bazel" in files, filename)
    return unittest.end(env)

_t0_test = unittest.make(_empty_local_path_test_impl)
_t1_test = unittest.make(_local_path_test_impl)
_t2_test = unittest.make(_missing_attr_test_impl)
_t3_test = unittest.make(_flutter_pub_hubs_reproducible_test_impl)
_t4_test = unittest.make(_maven_artifact_reproducible_test_impl)

def repo_metadata_test_suite(name):
    """Declares the repo_metadata unit tests.

    Args:
        name: The test suite name.
    """
    small_unittest_suite(name, _t0_test, _t1_test, _t2_test, _t3_test, _t4_test)
