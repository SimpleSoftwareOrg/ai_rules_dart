"""Tests of a plugin spoke's own SwiftPM resource bundles (`flutter_pub_swiftpm_own.bzl`, #282)."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("//flutter/private:flutter_pub_swiftpm_own.bzl", "swiftpm_own_content", "swiftpm_own_plan")

_MANIFEST = "ios/fake/Sources/fake/Resources/PrivacyInfo.xcprivacy"

_SPEC = json.encode({
    "own": {
        "name": "fake",
        "products": {},
        "traits": [],
        "targets": {
            "fake": {
                "c99name": "fake",
                "deps": [],
                "kind": "clang",
                "path": "Sources/fake",
                "public_header_files": ["F.h"],
                "public_headers": "include",
                "resources": [{"path": "Resources/PrivacyInfo.xcprivacy", "rule": "process"}],
                "settings": [],
                "sources": ["F.m"],
            },
            "plain": {"c99name": "plain", "deps": [], "kind": "swift", "path": "Sources/plain", "resources": [], "settings": [], "sources": ["P.swift"]},
        },
    },
    "root": "ios/fake",
})

def _path(files, path):
    return struct(exists = path in files, is_dir = False, basename = path.rsplit("/", 1)[-1], readdir = lambda: [])

def _ctx(spec):
    files = {_MANIFEST: True}
    return struct(attr = struct(swiftpm_own = spec), path = lambda p: _path(files, str(p)))

_CONTENT = """load("@rules_flutter//flutter:defs.bzl", "flutter_plugin")

flutter_plugin(
    name = "fake",
    visibility = ["//visibility:public"],
)
"""

def _plan_test_impl(ctx):
    env = unittest.begin(ctx)

    # A spoke whose plugin has no `own` is not changed.
    asserts.equals(env, None, swiftpm_own_plan(_ctx(""), "fake"))

    plan = swiftpm_own_plan(_ctx(_SPEC), "fake")

    # The bundle is `<Package>_<Target>.bundle`, made from the file under the plugin's SwiftPM directory.
    asserts.true(env, 'bundle = "fake_fake.bundle"' in plan.text, plan.text)
    asserts.true(env, "'" + _MANIFEST + "'" in plan.text.replace('"', "'"), plan.text)
    asserts.false(env, "plain" in plan.text, plan.text)

    # The manifest the bundle holds is the plugin's own, so the spoke drops it from the loose ones.
    asserts.equals(env, [_MANIFEST], plan.owned)
    asserts.equals(env, [":_fake__own_fake__apple_resources"], plan.carriers)
    asserts.true(env, "flutter_apple_plugin_resources(" in plan.text and 'lib = ":fake_bundle"' in plan.text, plan.text)
    return unittest.end(env)

_plan_test = unittest.make(_plan_test_impl)

def _content_test_impl(ctx):
    env = unittest.begin(ctx)
    plan = swiftpm_own_plan(_ctx(_SPEC), "fake")

    # No model package resources: `ios_libs` is new, and holds the carrier on iOS only.
    plain = swiftpm_own_content(_CONTENT, "fake", plan)
    asserts.true(env, plain.startswith("load(") and "flutter_apple_plugin_resources.bzl" in plain.split("\n\n")[0], plain)
    asserts.true(env, '    ios_libs = select({\n        "@platforms//os:ios": [":_fake__own_fake__apple_resources"],\n        "//conditions:default": [],\n    }),\n' in plain, plain)

    # With them, the carrier joins the resources of the model packages in the same branch.
    linked = _CONTENT.replace('    name = "fake",\n', '    name = "fake",\n    ios_libs = select({\n        "@platforms//os:ios": [":_fake_apple_ios__apple_resources"],\n        "//conditions:default": [],\n    }),\n')
    joined = swiftpm_own_content(linked, "fake", plan)
    asserts.equals(env, 1, joined.count("ios_libs"))
    asserts.true(env, '[":_fake_apple_ios__apple_resources", ":_fake__own_fake__apple_resources"]' in joined, joined)
    return unittest.end(env)

_content_test = unittest.make(_content_test_impl)

def swiftpm_own_spoke_test_suite(name):
    unittest.suite(
        name,
        partial.make(_plan_test, size = "small"),
        partial.make(_content_test, size = "small"),
    )
