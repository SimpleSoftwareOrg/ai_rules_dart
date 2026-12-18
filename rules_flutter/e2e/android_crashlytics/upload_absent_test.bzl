"""Checks that `<name>_crashlytics_upload` is omitted for non-release variants."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")

def _crashlytics_absent_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(env, ctx.attr.omitted, "%s must not emit %s_crashlytics_upload" % (ctx.attr.app, ctx.attr.app))
    return unittest.end(env)

_crashlytics_absent_test = unittest.make(
    _crashlytics_absent_impl,
    attrs = {
        "app": attr.string(),
        "omitted": attr.bool(),
    },
)

def crashlytics_upload_absent_test(name, app):
    _crashlytics_absent_test(
        name = name,
        app = app,
        omitted = native.existing_rule(app + "_crashlytics_upload") == None,
        size = "small",
    )
