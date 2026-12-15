"""Tests that the Android variant of an app and the flavor of its Dart application agree (#417).

`flutter build apk --flavor dev` picks the Gradle variant and sets `appFlavor` from one flag. With
these rules they are two values (`flutter_android_app(variant)` and `flutter_application(flavor)`),
so `flutter_android_app` of a Gradle model compares them in its per-ABI bundle
(`flutter_android_variant_bundle`): both set and different fails the build; the case of the first
letter does not count; a flavor on one side only is a warning, printed by the first ABI's bundle.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:flutter_android_application.bzl", "flutter_android_variant_bundle", "variant_flavor_check")
load("//flutter/private/android_model:targets.bzl", "variant_flavor")
load(":test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _flavored_app_impl(ctx):
    assets = ctx.actions.declare_directory(ctx.label.name + "_assets")
    ctx.actions.run_shell(outputs = [assets], command = "mkdir -p " + assets.path, toolchain = None)
    icu = ctx.actions.declare_file(ctx.label.name + "_icudtl.dat")
    ctx.actions.write(icu, "")
    aot = ctx.actions.declare_file(ctx.label.name + "_libapp.so")
    ctx.actions.write(aot, "")
    return [FlutterApplicationInfo(
        mode = "release",
        flavor = ctx.attr.flavor,
        aot_output = aot,
        aot_strip = False,
        kernel_dill = None,
        flutter_assets = assets,
        icu_data = icu,
        native_libs = [],
        plugins = [],
    )]

# A release application with a flavor, as `flutter_application(flavor = ...)` reports it.
_flavored_app = rule(implementation = _flavored_app_impl, attrs = {"flavor": attr.string()})

def _builds_impl(ctx):
    env = analysistest.begin(ctx)
    files = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    asserts.true(env, [f for f in files if f.basename.endswith("_libapp.so")], "the bundle carries the AOT library: %s" % files)
    return analysistest.end(env)

_builds_test = analysistest.make(_builds_impl)

def _fails_impl(ctx):
    env = analysistest.begin(ctx)
    for expected in ctx.attr.expected:
        asserts.expect_failure(env, expected)
    return analysistest.end(env)

_fails_test = analysistest.make(_fails_impl, expect_failure = True, attrs = {"expected": attr.string_list()})

def _variant_flavor_test_impl(ctx):
    env = unittest.begin(ctx)

    def variant(*flavors):
        return {"flavors": [{"name": f, "dimension": "d%d" % i} for i, f in enumerate(flavors)], "build_type": "release"}

    asserts.equals(env, "", variant_flavor(variant()))
    asserts.equals(env, "dev", variant_flavor(variant("dev")))

    # Two dimensions are joined as Gradle names the flavor (`BuildConfig.FLAVOR`, the variant
    # `devFreeRelease`), which is the name `flutter build apk --flavor devFree` takes.
    asserts.equals(env, "devFree", variant_flavor(variant("dev", "free")))
    asserts.equals(env, "devFreeArm", variant_flavor(variant("dev", "free", "arm")))
    return unittest.end(env)

_variant_flavor_test = unittest.make(_variant_flavor_test_impl)

def _check(variant, variant_flavor, app_flavor):
    return variant_flavor_check("//:app", "//:my_app", variant, variant_flavor, app_flavor)

def _flavor_check_test_impl(ctx):
    env = unittest.begin(ctx)

    # Agreeing: the same name, the case of its first letter aside, or no flavor on either side.
    asserts.equals(env, None, _check("devDebug", "dev", "dev"))
    asserts.equals(env, None, _check("devDebug", "dev", "Dev"))
    asserts.equals(env, None, _check("devFreeRelease", "devFree", "DevFree"))
    asserts.equals(env, None, _check("release", "", ""))

    # Both set and different: an error naming both, and the fix.
    found = _check("devDebug", "dev", "prod")
    asserts.true(env, found.error)
    for part in ("//:app", "`devDebug`", "`dev`", "//:my_app", "`prod`", 'flavor = \"dev\"', 'variant = \"prodDebug\"'):
        asserts.true(env, part in found.message, "%r is missing from %r" % (part, found.message))

    # Only the first letter's case is ignored.
    asserts.true(env, _check("devFreeDebug", "devFree", "devfree").error)

    # A flavor on one side only: a warning, which says it will be an error.
    found = _check("devRelease", "dev", "")
    asserts.false(env, found.error)
    for part in ("WARNING: //:app:", "`devRelease`", "`dev`", "no flavor", 'flavor = \"dev\"', "error in a later release"):
        asserts.true(env, part in found.message, "%r is missing from %r" % (part, found.message))
    found = _check("release", "", "dev")
    asserts.false(env, found.error)
    for part in ("WARNING: //:app:", "`release`", "`dev`", 'variant = \"devRelease\"', "error in a later release"):
        asserts.true(env, part in found.message, "%r is missing from %r" % (part, found.message))
    asserts.equals(env, 1, len(found.message.splitlines()))
    return unittest.end(env)

_flavor_check_test = unittest.make(_flavor_check_test_impl)

def android_flavor_test_suite(name):
    """Declares the variant and flavor tests.

    Args:
        name: The test_suite name.
    """
    for flavor in ("dev", "Dev", "prod", ""):
        _flavored_app(name = "%s_app_%s" % (name, flavor or "none"), flavor = flavor, tags = ["manual"])

    tests = []

    def bundle(case, variant, variant_flavor, app, flavor_warning = True):
        flutter_android_variant_bundle(
            name = "%s_%s_bundle_arm64_v8a" % (name, case),
            application = ":%s_app_%s" % (name, app),
            android_abi = "arm64-v8a",
            variant = variant,
            variant_flavor = variant_flavor,
            flavor_warning = flavor_warning,
            tags = ["manual"],
        )
        return ":%s_%s_bundle_arm64_v8a" % (name, case)

    # The failing case first: the variant of `dev` with the application of `prod` would be a mixed
    # app (the application id of `dev`, the Dart code and assets of `prod`).
    _fails_test(
        name = name + "_mismatch_fails",
        size = "small",
        target_under_test = bundle("mismatch", "devDebug", "dev", "prod"),
        expected = [
            "the Android variant `devDebug` has the flavor `dev`",
            "is built with the flavor `prod`",
            "_app_prod",
        ],
    )
    tests.append(name + "_mismatch_fails")

    for case, app in (("same", "dev"), ("capital", "Dev")):
        _builds_test(name = "%s_%s_builds" % (name, case), size = "small", target_under_test = bundle(case, "devDebug", "dev", app))
        tests.append("%s_%s_builds" % (name, case))

    # A flavor on one side only builds; the first ABI's bundle prints the warning, the others not.
    _builds_test(name = name + "_app_unflavored_builds", size = "small", target_under_test = bundle("app_unflavored", "devRelease", "dev", "none"))
    _builds_test(name = name + "_variant_unflavored_builds", size = "small", target_under_test = bundle("variant_unflavored", "release", "", "dev", flavor_warning = False))
    tests += [name + "_app_unflavored_builds", name + "_variant_unflavored_builds"]

    small_unittest_suite(name + "_unit", _variant_flavor_test, _flavor_check_test)
    tests.append(name + "_unit")

    native.test_suite(name = name, tests = tests)
