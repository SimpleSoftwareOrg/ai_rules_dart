"""What the `pod_source` rule writes for the archive of `extension.bzl`, which names files it does not have.

Not beside the rule's other tests: `@pod_source_fixture` is a dev dependency, and a load of it in
`//flutter/...` would break that pattern for every consumer. The release leaves this folder out (`.gitattributes`).
"""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("@pod_source_fixture//:model.bzl", "MODEL")

visibility("private")

def _outside_directories_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, ["r/inc/api", "r/src", "r/third_party/w", "r/third_party/y", "r/third_party/z"], MODEL["pods"]["ffi_fixture"].get("outside_directories"))
    return unittest.end(env)

_outside_directories_test = unittest.make(_outside_directories_test_impl)

def pod_source_fixture_test_suite(name):
    """Declares the suite.

    Args:
        name: The suite's name.
    """
    unittest.suite(name, partial.make(_outside_directories_test, size = "small"))
