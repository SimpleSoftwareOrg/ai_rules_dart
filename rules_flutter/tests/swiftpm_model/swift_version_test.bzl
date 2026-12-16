"""Tests for SwiftPM model host Swift version parsing, comparison, and build-time checking."""

load("@bazel_skylib//lib:partial.bzl", "partial")
load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter/private:flutter_pub_apple_swiftpm.bzl", "swiftpm_model_package_build")
load("//flutter/private:swiftpm_binary.bzl", "swiftpm_binary_build")
load(
    "//flutter/private:swiftpm_swift_version.bzl",
    "parse_swift_version",
    "swift_version_check",
    "swiftpm_host_swift",
    "swiftpm_swift_version_check",
)

def _parse_version_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        "6.4.2",
        parse_swift_version("Apple Swift version 6.4.2 (swiftlang-6.4.2.1.9 clang-2100.4.1.1)\nTarget: arm64-apple-macosx26.0"),
    )
    asserts.equals(env, "6.0", parse_swift_version("Apple Swift version 6.0 (swiftlang-6.0.0.9.10)"))
    asserts.equals(env, "6.4", parse_swift_version("Swift version 6.4-dev (LLVM abc)"))
    asserts.equals(env, "", parse_swift_version("xcode-select: error: tool 'swift' requires Xcode"))
    asserts.equals(env, "", parse_swift_version(""))
    return unittest.end(env)

_parse_version_test = unittest.make(_parse_version_impl)

def _check_logic_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, None, swift_version_check("6.4.2", "6.4.2", "warn", "//:swiftpm_model.json"))
    asserts.equals(env, None, swift_version_check("6.4.2", "6.4.2", "error", "//:swiftpm_model.json"))
    asserts.equals(env, None, swift_version_check("6.4.2", "", "warn", "//:swiftpm_model.json"))
    asserts.equals(env, None, swift_version_check("6.4.2", "", "error", "//:swiftpm_model.json"))
    asserts.equals(env, None, swift_version_check("6.4.2", "6.3.3", "off", "//:swiftpm_model.json"))
    asserts.equals(env, None, swift_version_check("", "6.3.3", "error", "//:swiftpm_model.json"))

    warn = swift_version_check("6.4.2", "6.3.3", "warn", "//:swiftpm_model.json", "//:swiftpm_pin")
    asserts.false(env, warn.error)
    for part in ("WARNING:", "//:swiftpm_model.json", "Swift 6.4.2", "Swift 6.3.3", "bazel run //:swiftpm_pin", "swiftpm_swift_version_check=off"):
        asserts.true(env, part in warn.message, "%r missing from %r" % (part, warn.message))

    err = swift_version_check("6.4.2", "6.3.3", "error", "//:swiftpm_model.json", "//:swiftpm_pin")
    asserts.true(env, err.error)
    for part in ("//:swiftpm_model.json", "Swift 6.4.2", "Swift 6.3.3", "bazel run //:swiftpm_pin", "swiftpm_swift_version_check=warn"):
        asserts.true(env, part in err.message, "%r missing from %r" % (part, err.message))
    return unittest.end(env)

_check_logic_test = unittest.make(_check_logic_impl)

def _wiring_impl(ctx):
    env = unittest.begin(ctx)
    package = {
        "name": "Pkg",
        "products": {"Lib": ["Native", "Swifty"]},
        "source": {"archive": "https://example.com/a.tar.gz", "revision": "r", "sha256": "a" * 64, "url": "https://example.com/x", "version": "1.0.0"},
        "targets": {
            "Native": {
                "c99name": "Native",
                "deps": [],
                "kind": "clang",
                "path": "Sources/Native",
                "public_header_files": ["Native.h"],
                "public_headers": "include",
                "resources": [],
                "settings": [],
                "sources": ["Native.m"],
            },
            "Swifty": {
                "c99name": "Swifty",
                "deps": [],
                "kind": "swift",
                "path": "Sources/Swifty",
                "resources": [],
                "settings": [],
                "sources": ["Swifty.swift"],
            },
        },
        "traits": [],
    }
    check = "@flutter_swiftpm_checks//:check_0"
    built = swiftpm_model_package_build("pkg", package, {}, {}, version_checks = [check])
    asserts.true(env, built.ok, built.error)
    asserts.true(env, "implementation_deps = [\"@flutter_swiftpm_checks//:check_0\"]" in built.text, built.text)
    asserts.true(env, "checks = [\"@flutter_swiftpm_checks//:check_0\"]" in built.text, built.text)

    binary = swiftpm_binary_build("sentry-cocoa", "Sentry", "Sentry.xcframework", "dynamic", version_checks = [check])
    asserts.true(env, "glob([\"Sentry.xcframework/**\"]) + [\"@flutter_swiftpm_checks//:check_0\"]" in binary, binary)
    return unittest.end(env)

_wiring_test = unittest.make(_wiring_impl)

def _pass_analysis_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    asserts.equals(env, 0, len(actions), "swift version check must add zero actions")
    return analysistest.end(env)

_pass_warn_test = analysistest.make(
    _pass_analysis_impl,
    config_settings = {
        str(Label("//flutter:swiftpm_swift_version_check")): "warn",
    },
)

_pass_off_test = analysistest.make(
    _pass_analysis_impl,
    config_settings = {
        str(Label("//flutter:swiftpm_swift_version_check")): "off",
    },
)

_pass_error_test = analysistest.make(
    _pass_analysis_impl,
    config_settings = {
        str(Label("//flutter:swiftpm_swift_version_check")): "error",
    },
)

def _fail_error_impl(ctx):
    env = analysistest.begin(ctx)
    for part in ("//:swiftpm_model.json", "Swift 6.4.2", "Swift 6.3.3", "bazel run //:swiftpm_pin"):
        asserts.expect_failure(env, part)
    return analysistest.end(env)

_fail_error_test = analysistest.make(
    _fail_error_impl,
    expect_failure = True,
    config_settings = {
        str(Label("//flutter:swiftpm_swift_version_check")): "error",
    },
)

def swiftpm_swift_version_test_suite(name):
    """Declares unit and analysis tests for `swiftpm_swift_version`.

    Args:
        name: The test suite name.
    """
    swiftpm_host_swift(name = name + "_host_match", version = "6.4.2")
    swiftpm_host_swift(name = name + "_host_mismatch", version = "6.3.3")
    swiftpm_host_swift(name = name + "_host_empty", version = "")

    swiftpm_swift_version_check(
        name = name + "_check_match",
        host_swift = ":" + name + "_host_match",
        model_file = "//:swiftpm_model.json",
        pinned_swift = "6.4.2",
        tags = ["manual"],
    )
    swiftpm_swift_version_check(
        name = name + "_check_mismatch",
        host_swift = ":" + name + "_host_mismatch",
        model_file = "//:swiftpm_model.json",
        pinned_swift = "6.4.2",
        tags = ["manual"],
    )
    swiftpm_swift_version_check(
        name = name + "_check_linux",
        host_swift = ":" + name + "_host_empty",
        model_file = "//:swiftpm_model.json",
        pinned_swift = "6.4.2",
        tags = ["manual"],
    )
    swiftpm_swift_version_check(
        name = name + "_check_off_select",
        host_swift = select({
            str(Label("//flutter:swiftpm_swift_version_check_off")): None,
            "//conditions:default": ":" + name + "_host_mismatch",
        }),
        model_file = "//:swiftpm_model.json",
        pinned_swift = "6.4.2",
        tags = ["manual"],
    )

    _pass_error_test(name = name + "_match_error_passes", size = "small", target_under_test = ":" + name + "_check_match")
    _pass_error_test(name = name + "_linux_error_passes", size = "small", target_under_test = ":" + name + "_check_linux")
    _pass_warn_test(name = name + "_mismatch_warn_passes", size = "small", target_under_test = ":" + name + "_check_mismatch")
    _pass_off_test(name = name + "_mismatch_off_passes", size = "small", target_under_test = ":" + name + "_check_mismatch")
    _fail_error_test(name = name + "_mismatch_error_fails", size = "small", target_under_test = ":" + name + "_check_mismatch")
    _pass_off_test(name = name + "_select_off_passes", size = "small", target_under_test = ":" + name + "_check_off_select")
    _fail_error_test(name = name + "_select_error_fails", size = "small", target_under_test = ":" + name + "_check_off_select")

    unittest.suite(
        name + "_unit",
        partial.make(_parse_version_test, size = "small"),
        partial.make(_check_logic_test, size = "small"),
        partial.make(_wiring_test, size = "small"),
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_match_error_passes",
            ":" + name + "_linux_error_passes",
            ":" + name + "_mismatch_warn_passes",
            ":" + name + "_mismatch_off_passes",
            ":" + name + "_mismatch_error_fails",
            ":" + name + "_select_off_passes",
            ":" + name + "_select_error_fails",
        ],
    )
