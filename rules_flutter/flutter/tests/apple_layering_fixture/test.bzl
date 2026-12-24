"""Tests proving package(features = ["layering_check"]) still checks user cc_library targets while our ObjC plugin targets opt out, and what `pod_library` hands to its targets."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@rules_cc//cc:cc_library.bzl", "cc_library")
load("//flutter:ios.bzl", "flutter_apple_plugin_library")
load("//flutter:macos.bzl", "flutter_apple_plugin_objc_library")
load("//flutter/private/apple_model:targets.bzl", "pod_library")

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

def _fixture_pod(sources, module_name, headers = []):
    """Returns the pod entry of the model for one fixture pod.

    `pod_library` prefixes every source and header with `<root>/`. The fixture root
    `//flutter/tests` therefore turns each name into the label of that file in this package.

    Args:
        sources: Source filenames in this package.
        module_name: Clang/Swift module name for the pod.
        headers: Header filenames in this package.

    Returns:
        Dict matching the pod structure read by `pod_library` and its helpers.
    """
    return {
        "build": {"module_name": module_name, "swift_version": None},
        "compiler_flags_by_file": {},
        "dependencies": [],
        "features": {
            "info_plist": False,
            "on_demand_resources": False,
            "prepare_command": None,
            "script_phases": [],
        },
        "flags": {"pod": {}, "target": {}, "user": {}},
        "framework_deps": [],
        "frameworks": [],
        "headers": {
            "all": ["apple_layering_fixture:" + h for h in headers],
            "mapped": {},
            "private": [],
            "public": {},
        },
        "libraries": [],
        "non_arc_sources": [],
        "resource_bundles": {},
        "resources": [],
        "source": "//flutter/tests/apple_layering_fixture",
        "sources": ["apple_layering_fixture:" + s for s in sources],
        "vendored": {
            "dynamic_frameworks": [],
            "dynamic_libraries": [],
            "static_frameworks": [],
            "static_libraries": [],
            "xcframeworks": [],
        },
        "version": "0.1.0",
        "weak_frameworks": [],
    }

def _fixture_model(name):
    """Returns the model `pod_library` reads for the named fixture pod.

    Args:
        name: The fixture pod target name.

    Returns:
        Dict matching the model structure read by `pod_library` and `pod_flags`.
    """
    return {
        "deps": {
            name: {
                "framework": False,
                "label": "//flutter/tests/apple_layering_fixture:" + name,
                "root": "//flutter/tests",
            },
        },
        "engine": "",
        "min_os": "15.0",
        "model": "//flutter/tests/apple_layering_fixture:BUILD.bazel",
        "project": {"*": {}},
    }

def _fixture_store():
    """Returns the store of a fixture pod, with no generated files or refusals."""
    return struct(
        cannot = [],
        here = "",
        module_map = [],
        private = [],
        public = [],
        umbrella = [],
        words = lambda words: words,
        workspace_root = lambda _label: "",
    )

def _pod_layering_check_test_impl(ctx):
    """Pins -layering_check on Objective-C and mixed pod libraries, and its absence on Swift-only."""
    env = unittest.begin(ctx)
    asserts.true(
        env,
        "-layering_check" in ctx.attr.objc_pod_features,
        "Expected objc_pod to carry -layering_check in features, got: %s" % ctx.attr.objc_pod_features,
    )
    asserts.true(
        env,
        any(["-layering_check" in features for features in ctx.attr.mixed_pod_features.values()]),
        "Expected at least one target declared by mixed_pod to carry -layering_check in features, got: %s" % ctx.attr.mixed_pod_features,
    )
    asserts.false(
        env,
        "-layering_check" in ctx.attr.swift_pod_features,
        "Expected swift_pod to omit -layering_check from features, got: %s" % ctx.attr.swift_pod_features,
    )
    return unittest.end(env)

_pod_layering_check_test = unittest.make(
    _pod_layering_check_test_impl,
    attrs = {
        "mixed_pod_features": attr.string_list_dict(mandatory = True),
        "objc_pod_features": attr.string_list(mandatory = True),
        "swift_pod_features": attr.string_list(mandatory = True),
    },
)

def _pod_included_sources_test_impl(ctx):
    """A source that another source includes, from the pod or beside it, is an input of every compile of the pod."""
    env = unittest.begin(ctx)
    asserts.true(env, any([f.endswith("outside/src.h") for f in ctx.attr.textual_hdrs]), "textual_hdrs: %s" % ctx.attr.textual_hdrs)
    asserts.equals(env, 1, len([f for f in ctx.attr.textual_hdrs if f.endswith("Pure.m")]), "textual_hdrs: %s" % ctx.attr.textual_hdrs)
    return unittest.end(env)

_pod_included_sources_test = unittest.make(
    _pod_included_sources_test_impl,
    attrs = {"textual_hdrs": attr.string_list(mandatory = True)},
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
    pod_library(
        "objc_pod",
        _fixture_pod(["Pure.m"], "ObjcPod", headers = ["Pure.h"]),
        _fixture_model("objc_pod"),
        _fixture_store(),
        tags = ["manual"],
    )
    pod_library(
        "mixed_pod",
        _fixture_pod(["Mixed.swift", "Pure.m"], "MixedPod", headers = ["Pure.h"]),
        _fixture_model("mixed_pod"),
        _fixture_store(),
        tags = ["manual"],
    )
    pod_library(
        "swift_pod",
        _fixture_pod(["Mixed.swift"], "SwiftPod"),
        _fixture_model("swift_pod"),
        _fixture_store(),
        tags = ["manual"],
    )
    pod_library(
        "including_pod",
        _fixture_pod(["Pure.m"], "IncludingPod", headers = ["Pure.h"]) | {"included_sources": ["Pure.m"], "outside_directories": ["outside"]},
        _fixture_model("including_pod"),
        _fixture_store(),
        tags = ["manual"],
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
    _pod_layering_check_test(
        name = "pod_layering_check_test",
        size = "small",
        mixed_pod_features = {
            rule_name: [str(f) for f in rule.get("features") or []]
            for rule_name, rule in rules.items()
            if rule_name.startswith("mixed_pod")
        },
        objc_pod_features = [str(f) for f in rules["objc_pod"].get("features") or []],
        swift_pod_features = [str(f) for f in rules["swift_pod"].get("features") or []],
    )
    _pod_included_sources_test(
        name = "pod_included_sources_test",
        size = "small",
        textual_hdrs = [str(f) for f in rules["including_pod"].get("textual_hdrs") or []],
    )
    native.test_suite(
        name = name,
        tests = [
            ":plugin_objc_optout_test",
            ":pod_included_sources_test",
            ":pod_layering_check_test",
            ":user_cc_keeps_layering_check_test",
        ],
    )
