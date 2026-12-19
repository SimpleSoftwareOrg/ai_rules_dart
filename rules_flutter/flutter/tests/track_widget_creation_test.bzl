"""`flutter_test(track_widget_creation)` takes a plain bool only (#1309)."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:flutter_test.bzl", "track_widget_creation_problem")

visibility(["//flutter/tests/..."])

def _plain_values_impl(ctx):
    """Unset, True and False are what the initializer reads."""
    env = unittest.begin(ctx)
    for value in [None, True, False]:
        asserts.equals(env, None, track_widget_creation_problem(value), "value %r" % value)
    return unittest.end(env)

def _select_impl(ctx):
    """A select() fails, even one whose every branch is True, instead of building a test tracked only in part."""
    env = unittest.begin(ctx)
    for value in [
        select({"//conditions:default": True}),
        select({"@platforms//os:linux": True, "//conditions:default": False}),
    ]:
        problem = track_widget_creation_problem(value)
        asserts.true(env, problem != None, "a select() must be refused")
        asserts.true(env, "not a select" in (problem or ""), "the error names the select(): %r" % problem)
    return unittest.end(env)

_plain_values_test = unittest.make(_plain_values_impl)
_select_test = unittest.make(_select_impl)

def track_widget_creation_test_suite(name):
    unittest.suite(name, _plain_values_test, _select_test)
