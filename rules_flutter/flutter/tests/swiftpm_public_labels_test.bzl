"""Unit and analysis tests for `@<hub>//spm/<identity>:<product>` and `flutter_swiftpm_pin(extra_products = ...)`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:ios.bzl", "flutter_swiftpm_pin")
load("//flutter/private:flutter_pub_apple_swiftpm.bzl", "swiftpm_model_package_build")
load("//flutter/private:flutter_pub_lock_hub.bzl", "flutter_pub_hub_files", "hub_spm_build_files")

visibility(["//flutter/tests/..."])

def _hub_spm_build_files_impl(ctx):
    env = unittest.begin(ctx)
    files = hub_spm_build_files({
        "empty-pkg": {},
        "firebase-ios-sdk": {
            "FirebaseCore": "@swift_firebase-ios-sdk_aaa//:FirebaseCore",
            "FirebaseMessaging": "@swift_firebase-ios-sdk_aaa//:FirebaseMessaging",
        },
        "googleutilities": {
            "GULEnvironment": "@swift_googleutilities_bbb//:GULEnvironment",
        },
    })
    asserts.equals(
        env,
        ["spm/firebase-ios-sdk/BUILD.bazel", "spm/googleutilities/BUILD.bazel"],
        sorted(files.keys()),
    )
    firebase_build = files["spm/firebase-ios-sdk/BUILD.bazel"]
    for snippet in [
        'name = "FirebaseCore"',
        'actual = "@swift_firebase-ios-sdk_aaa//:FirebaseCore"',
        'name = "FirebaseMessaging"',
        'actual = "@swift_firebase-ios-sdk_aaa//:FirebaseMessaging"',
        'visibility = ["//visibility:public"]',
    ]:
        asserts.true(env, snippet in firebase_build, "%r not in:\n%s" % (snippet, firebase_build))
    asserts.true(
        env,
        firebase_build.index('"FirebaseCore"') < firebase_build.index('"FirebaseMessaging"'),
        "products should be sorted",
    )
    return unittest.end(env)

_hub_spm_build_files_test = unittest.make(_hub_spm_build_files_impl)

def _hub_files_with_spm_impl(ctx):
    env = unittest.begin(ctx)
    plain = flutter_pub_hub_files("deps", ["a"], {}, {}, "{}")
    asserts.equals(env, [], [k for k in plain.keys() if k.startswith("spm/")])

    with_spm = flutter_pub_hub_files(
        "deps",
        ["a"],
        {},
        {},
        "{}",
        spm_products = {
            "firebase-ios-sdk": {
                "FirebaseMessaging": "@swift_firebase-ios-sdk_aaa//:FirebaseMessaging",
            },
        },
    )
    asserts.true(env, "spm/firebase-ios-sdk/BUILD.bazel" in with_spm, str(with_spm.keys()))
    asserts.true(
        env,
        "@swift_firebase-ios-sdk_aaa//:FirebaseMessaging" in with_spm["spm/firebase-ios-sdk/BUILD.bazel"],
    )
    return unittest.end(env)

_hub_files_with_spm_test = unittest.make(_hub_files_with_spm_impl)

def _resource_bundle_product_impl(ctx):
    env = unittest.begin(ctx)
    pkg = {
        "name": "Firebase",
        "products": {"FirebaseMessaging": ["FirebaseMessaging"]},
        "source": {
            "archive": "https://example.com/fb.tar.gz",
            "revision": "r",
            "sha256": "a" * 64,
            "url": "https://github.com/firebase/firebase-ios-sdk",
            "version": "13.1.1",
        },
        "targets": {
            "FirebaseMessaging": {
                "c99name": "FirebaseMessaging",
                "deps": [],
                "kind": "swift",
                "path": "FirebaseMessaging/Sources",
                "resources": [{"path": "Resources/PrivacyInfo.xcprivacy", "rule": "process"}],
                "settings": [],
                "sources": ["Messaging.swift"],
            },
        },
        "traits": [],
    }
    built = swiftpm_model_package_build(
        "firebase-ios-sdk",
        pkg,
        {},
        {},
        {"FirebaseMessaging": {"Resources/PrivacyInfo.xcprivacy": ["Resources/PrivacyInfo.xcprivacy"]}},
    )
    asserts.true(env, built.ok, built.error)
    for snippet in [
        'bundle = "Firebase_FirebaseMessaging.bundle"',
        'data = [":FirebaseMessaging_bundle"]',
        'name = "FirebaseMessaging"',
        'actual = ":FirebaseMessaging_lib"',
        'visibility = ["//visibility:public"]',
    ]:
        asserts.true(env, snippet in built.text, "%r not in:\n%s" % (snippet, built.text))
    return unittest.end(env)

_resource_bundle_product_test = unittest.make(_resource_bundle_product_impl)

def _pin_macro_args_impl(ctx):
    env = analysistest.begin(ctx)
    args = ctx.attr.observed_args
    if ctx.attr.expect_extra:
        asserts.equals(
            env,
            [
                "--extra-product",
                "firebase-ios-sdk:FirebaseMessaging",
                "--extra-product",
                "firebase-ios-sdk:FirebaseStorage",
            ],
            [args[i] for i in range(len(args)) if args[i] == "--extra-product" or (i > 0 and args[i - 1] == "--extra-product")],
        )
    else:
        asserts.false(env, "--extra-product" in args)
    return analysistest.end(env)

_pin_macro_args_test = analysistest.make(
    _pin_macro_args_impl,
    attrs = {
        "expect_extra": attr.bool(mandatory = True),
        "observed_args": attr.string_list(mandatory = True),
    },
)

def swiftpm_public_labels_test_suite(name):
    """Declares tests for `@<hub>//spm/<identity>:<product>` and `extra_products`.

    Args:
        name: The test suite name.
    """
    flutter_swiftpm_pin(
        name = "_pin_default_under_test",
        tags = ["manual"],
    )
    flutter_swiftpm_pin(
        name = "_pin_extra_under_test",
        extra_products = {"firebase-ios-sdk": ["FirebaseStorage", "FirebaseMessaging"]},
        tags = ["manual"],
    )

    # Verify the rule args created by flutter_swiftpm_pin via native.existing_rule().
    default_args = native.existing_rule("_pin_default_under_test")["args"]
    extra_args = native.existing_rule("_pin_extra_under_test")["args"]

    _pin_macro_args_test(
        name = "swiftpm_pin_default_args_test",
        target_under_test = ":_pin_default_under_test",
        expect_extra = False,
        observed_args = default_args,
    )
    _pin_macro_args_test(
        name = "swiftpm_pin_extra_args_test",
        target_under_test = ":_pin_extra_under_test",
        expect_extra = True,
        observed_args = extra_args,
    )

    unittest.suite(
        name + "_unit",
        _hub_spm_build_files_test,
        _hub_files_with_spm_test,
        _resource_bundle_product_test,
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":swiftpm_pin_default_args_test",
            ":swiftpm_pin_extra_args_test",
        ],
    )
