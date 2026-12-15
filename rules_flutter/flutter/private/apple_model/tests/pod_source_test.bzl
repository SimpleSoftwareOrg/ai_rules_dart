"""Unit tests for how a pod's source is laid out: the flatten of an archive and its AppleDouble files."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private/apple_model:pod_source.bzl", "appledouble_names", "flattened_root", "system_tar")

visibility(["//flutter/private/apple_model/..."])

def _dir(name):
    return struct(basename = name, is_dir = True)

def _file(name):
    return struct(basename = name, is_dir = False)

def _appledouble_names_test_impl(ctx):
    env = unittest.begin(ctx)

    # The tree of FirebaseAnalytics-12.19.0.tar.gz, tarred on a Mac: `._X` beside each `X`.
    asserts.equals(env, {"._FirebaseAnalytics-12.19.0": True}, appledouble_names(["._FirebaseAnalytics-12.19.0", "FirebaseAnalytics-12.19.0"]))
    asserts.equals(env, {"._Frameworks": True, "._LICENSE": True}, appledouble_names(["Frameworks", "._LICENSE", "LICENSE", "._Frameworks"]))

    # A `._` name with nothing beside it is a file of the pod, and so is `._` alone.
    asserts.equals(env, {}, appledouble_names(["._Orphan", "Other"]))
    asserts.equals(env, {}, appledouble_names(["._", "Pod"]))
    asserts.equals(env, {}, appledouble_names([]))
    return unittest.end(env)

_appledouble_names_test = unittest.make(_appledouble_names_test_impl)

def _flattened_root_test_impl(ctx):
    env = unittest.begin(ctx)

    # cocoapods-downloader: an archive that holds one directory is that directory.
    asserts.equals(env, "Pod-1.0", flattened_root([_dir("Pod-1.0")], True))
    asserts.equals(env, None, flattened_root([_file("Pod.h")], True))
    asserts.equals(env, None, flattened_root([_dir("A"), _dir("B")], True))
    asserts.equals(env, None, flattened_root([], True))

    # The system `tar` reads `._FirebaseAnalytics-12.19.0` as attributes: one directory is left (#907).
    firebase = [_file("._FirebaseAnalytics-12.19.0"), _dir("FirebaseAnalytics-12.19.0")]
    asserts.equals(env, "FirebaseAnalytics-12.19.0", flattened_root(firebase, True))

    # `unzip` keeps it, so CocoaPods sees two entries and does not flatten.
    asserts.equals(env, None, flattened_root(firebase, False))

    # Only AppleDouble files drop out: a build file or an orphan `._` entry still counts.
    asserts.equals(env, None, flattened_root([_dir("Pod"), _file("._Pod"), _file("BUILD")], True))
    asserts.equals(env, None, flattened_root([_dir("Pod"), _file("._Other")], True))
    return unittest.end(env)

_flattened_root_test = unittest.make(_flattened_root_test_impl)

def _system_tar_test_impl(ctx):
    env = unittest.begin(ctx)
    for kind in ["tar", "tar.gz", "tar.bz2", "tar.xz"]:
        asserts.true(env, system_tar({"flatten": True, "kind": "http", "type": kind}), kind)
        asserts.true(env, system_tar({"flatten": False, "kind": "http", "type": kind}), kind)
    asserts.false(env, system_tar({"flatten": False, "kind": "http", "type": "zip"}))

    # A git source fetched as the forge's archive and a pub archive carry no `flatten`: CocoaPods
    # clones the one and pub extracts the other, both keep `._` files.
    asserts.false(env, system_tar({"kind": "http", "strip_prefix": "lib-abc", "type": "tar.gz"}))
    asserts.false(env, system_tar({"kind": "git"}))
    return unittest.end(env)

_system_tar_test = unittest.make(_system_tar_test_impl)

def pod_source_test_suite(name):
    """Declares the suite: one `small` test target per test.

    Args:
        name: The suite's name.
    """
    unittest.suite(
        name,
        *[partial.make(test, size = "small") for test in [
            _appledouble_names_test,
            _flattened_root_test,
            _system_tar_test,
        ]]
    )
