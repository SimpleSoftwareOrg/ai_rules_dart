"""Tests that a macOS app build for two CPU types fails at analysis (#428)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter/private:apple_bundle_version.bzl", "flutter_apple_bundle_version")
load("//flutter/private:flutter_apple_plugins_aggregator.bzl", "flutter_apple_plugins_aggregator")
load(
    "//flutter/private:flutter_macos_application.bzl",
    "flutter_macos_framework",
    "flutter_macos_kernel_blob",
    "flutter_macos_native_libs",
    "flutter_macos_privacy_manifests",
)
load("//flutter/private:flutter_macos_registrant.bzl", "flutter_macos_registrant")
load("//flutter/private:macos_one_cpu.bzl", "macos_two_cpus_error")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")
load(":apple_bundling.bzl", "fake_application")

visibility(["//flutter/tests/..."])

# The text #428 asks for, word for word.
_TWO_CPUS_ERROR = (
    "flutter_macos_app: --macos_cpus has arm64 and x86_64, but these rules build the Dart code " +
    "for one CPU type only. Build one app for each CPU type, on a Mac of that type. See the " +
    "macOS section of the rules_flutter README."
)

_MACOS_CPUS = "//command_line_option:macos_cpus"

def _error_text_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, _TWO_CPUS_ERROR, macos_two_cpus_error(["arm64", "x86_64"]))

    # The order of the flag, each CPU type once.
    asserts.equals(
        env,
        _TWO_CPUS_ERROR.replace("arm64 and x86_64", "x86_64 and arm64"),
        macos_two_cpus_error(["x86_64", "arm64", "x86_64"]),
    )
    asserts.true(
        env,
        "has arm64, arm64e and x86_64, but" in macos_two_cpus_error(["arm64", "arm64e", "x86_64"]),
    )

    # No flag, one CPU type, or one CPU type named twice: nothing to refuse.
    asserts.equals(env, None, macos_two_cpus_error([]))
    asserts.equals(env, None, macos_two_cpus_error(["arm64"]))
    asserts.equals(env, None, macos_two_cpus_error(["x86_64"]))
    asserts.equals(env, None, macos_two_cpus_error(["arm64", "arm64"]))
    return unittest.end(env)

_error_text_test = unittest.make(_error_text_test_impl)

def _analyzes_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.true(env, analysistest.target_under_test(env) != None)
    return analysistest.end(env)

_one_cpu_analyzes_test = analysistest.make(
    _analyzes_test_impl,
    config_settings = {"//command_line_option:compilation_mode": "opt", _MACOS_CPUS: ["arm64"]},
)

_two_cpus_analyzes_test = analysistest.make(
    _analyzes_test_impl,
    config_settings = {"//command_line_option:compilation_mode": "opt", _MACOS_CPUS: ["arm64", "x86_64"]},
)

def macos_cpus_test_suite(name):
    """Declares the fixtures and tests of a macOS build for one and two CPU types.

    Two CPU types fail in a transition, which `analysistest` cannot observe
    (`--allow_analysis_failures` covers rule implementations only). The
    refusal itself is checked by `bazel build --nobuild` of a real app in
    `e2e/macos_example/e2e.yaml`; here are its text and the builds that must
    still analyze.

    Args:
      name: Prefix for every target declared here, and the suite's name.
    """
    small_unittest_suite(name + "_unit", _error_text_test)

    app = name + "_app"
    fake_application(
        name = app,
        tags = ["manual"],
    )

    # Every macOS rule that reads the application, with one CPU type.
    tests = [name + "_unit"]
    for kind, rule in {
        "framework": flutter_macos_framework,
        "kernel_blob": flutter_macos_kernel_blob,
        "native_libs": flutter_macos_native_libs,
        "privacy_manifests": flutter_macos_privacy_manifests,
        "registrant": flutter_macos_registrant,
    }.items():
        target = "%s_%s" % (name, kind)
        rule(
            name = target,
            application = app,
            tags = ["manual"],
        )
        _one_cpu_analyzes_test(
            name = target + "_one_cpu_analyzes",
            target_under_test = target,
            size = "small",
        )
        tests.append(target + "_one_cpu_analyzes")

    for platform in ["ios", "macos"]:
        flutter_apple_plugins_aggregator(
            name = "%s_%s_plugins" % (name, platform),
            application = app,
            platform = platform,
            tags = ["manual"],
        )
        flutter_apple_bundle_version(
            name = "%s_%s_version" % (name, platform),
            application = app,
            platform_type = platform,
            tags = ["manual"],
        )

    # `--macos_cpus` means nothing to an iOS app: a `.bazelrc` that sets it
    # for other targets leaves the iOS targets of these rules alone.
    for kind in ["plugins", "version"]:
        _one_cpu_analyzes_test(
            name = "%s_macos_%s_one_cpu_analyzes" % (name, kind),
            target_under_test = "%s_macos_%s" % (name, kind),
            size = "small",
        )
        _two_cpus_analyzes_test(
            name = "%s_ios_%s_two_cpus_analyzes" % (name, kind),
            target_under_test = "%s_ios_%s" % (name, kind),
            size = "small",
        )
        tests.extend([
            "%s_macos_%s_one_cpu_analyzes" % (name, kind),
            "%s_ios_%s_two_cpus_analyzes" % (name, kind),
        ])

    native.test_suite(
        name = name,
        tests = tests,
    )
