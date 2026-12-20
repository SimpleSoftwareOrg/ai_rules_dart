"""Tests proving package(features = ["layering_check"]) still checks user cc_library targets while our ObjC plugin targets opt out."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("//flutter:ios.bzl", "flutter_apple_plugin_library")
load("//flutter:macos.bzl", "flutter_apple_plugin_objc_library")

_LayeringFeatureInfo = provider(
    doc = "Resolved layering_check feature state recorded on target.",
    fields = ["entries"],
)

def _collect_layering_aspect_impl(target, ctx):
    if ctx.rule.kind == "cc_library":
        return [_LayeringFeatureInfo(entries = [
            "%s:enabled=%s:disabled=%s" % (
                str(target.label),
                "layering_check" in ctx.features,
                "layering_check" in ctx.disabled_features,
            ),
        ])]
    return [_LayeringFeatureInfo(entries = [])]

_collect_layering_aspect = aspect(
    implementation = _collect_layering_aspect_impl,
    attr_aspects = [],
)

def _probe_impl(ctx):
    return [ctx.attr.target[_LayeringFeatureInfo]]

_probe = rule(
    doc = "Forwards _LayeringFeatureInfo collected via aspect on target.",
    implementation = _probe_impl,
    attrs = {
        "target": attr.label(
            aspects = [_collect_layering_aspect],
            doc = "Target whose resolved layering_check feature state to report.",
        ),
    },
)

def _user_cc_keeps_layering_check_test_impl(ctx):
    env = analysistest.begin(ctx)
    entries = analysistest.target_under_test(env)[_LayeringFeatureInfo].entries
    asserts.true(
        env,
        any([e.endswith(":user_cc:enabled=True:disabled=False") for e in entries]),
        "Expected user cc_library to keep layering_check enabled in package(features=['layering_check']), got: %s" % entries,
    )
    return analysistest.end(env)

_user_cc_keeps_layering_check_test = analysistest.make(_user_cc_keeps_layering_check_test_impl)

def _plugin_objc_optout_test_impl(ctx):
    env = unittest.begin(ctx)
    for target_name, features in [
        ("_plugin_lib__objc", ctx.attr.plugin_lib_objc_features),
        ("_mixed_plugin__objc", ctx.attr.mixed_objc_features),
        ("_mixed_plugin__objc_module", ctx.attr.mixed_objc_module_features),
        ("_direct_objc__objc", ctx.attr.direct_objc_features),
    ]:
        asserts.true(
            env,
            "-layering_check" in features,
            "Expected %s to carry -layering_check under package(features=['layering_check']), got: %s" % (target_name, features),
        )
    return unittest.end(env)

_plugin_objc_optout_test = unittest.make(
    _plugin_objc_optout_test_impl,
    attrs = {
        "direct_objc_features": attr.string_list(mandatory = True),
        "mixed_objc_features": attr.string_list(mandatory = True),
        "mixed_objc_module_features": attr.string_list(mandatory = True),
        "plugin_lib_objc_features": attr.string_list(mandatory = True),
    },
)

def apple_layering_fixture_tests(name):
    """Declares fixture targets under package(features = ['layering_check']) and their tests.

    Args:
        name: Suite target name.
    """
    cc_library(
        name = "user_cc",
        srcs = ["Sibling.cc"],
        hdrs = ["Sibling.h"],
        tags = ["manual"],
    )
    flutter_apple_plugin_library(
        name = "plugin_lib",
        srcs = [
            "Pure.h",
            "Pure.m",
        ],
        module_name = "apple_layering_plugin_lib",
        platform = "ios",
        tags = ["manual"],
    )
    flutter_apple_plugin_library(
        name = "mixed_plugin",
        srcs = [
            "Mixed.swift",
            "Pure.h",
            "Pure.m",
        ],
        module_name = "apple_layering_mixed_lib",
        platform = "ios",
        tags = ["manual"],
    )
    flutter_apple_plugin_objc_library(
        name = "direct_objc",
        srcs = ["Pure.m"],
        hdrs = ["Pure.h"],
        module_name = "apple_layering_direct_objc",
        platform = "ios",
    )
    rules = native.existing_rules()
    _probe(name = "probe_user_cc", tags = ["manual"], target = ":user_cc")

    _user_cc_keeps_layering_check_test(
        name = "user_cc_keeps_layering_check_test",
        size = "small",
        target_under_test = ":probe_user_cc",
    )
    _plugin_objc_optout_test(
        name = "plugin_objc_optout_test",
        size = "small",
        direct_objc_features = [str(f) for f in rules["_direct_objc__objc"].get("features") or []],
        mixed_objc_features = [str(f) for f in rules["_mixed_plugin__objc"].get("features") or []],
        mixed_objc_module_features = [str(f) for f in rules["_mixed_plugin__objc_module"].get("features") or []],
        plugin_lib_objc_features = [str(f) for f in rules["_plugin_lib__objc"].get("features") or []],
    )
    native.test_suite(
        name = name,
        tests = [
            ":plugin_objc_optout_test",
            ":user_cc_keeps_layering_check_test",
        ],
    )
