"""Tests for `flutter_native_library` without and with the deprecated `binding_contract` (#921).

Without the attribute the wrapper builds and its provider's `binding_contract`
is empty. With it the wrapper still builds, keeps the files in the provider
until 2.0.0, and prints one deprecation warning: `print()` output cannot be
seen by an analysis test, so the warning's text is checked through
`binding_contract_deprecation`, the function the rule prints.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("//flutter:defs.bzl", "flutter_native_library")
load("//flutter:providers.bzl", "FlutterNativeLibraryInfo")
load("//flutter/private:flutter_native_library.bzl", "binding_contract_deprecation")
load(":test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

# The fixture's library is named for the target platform (.so on Linux, .dylib
# on macOS), so both cases are analysed for Linux on every host.
_LINUX = {"//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64"))}

def _basenames(files):
    # lint-allow: depset-flatten one wrapper's own files in a test
    return sorted([f.basename for f in files.to_list()])

def _without_contract_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[FlutterNativeLibraryInfo]
    asserts.equals(env, ["libasset_fixture.so"], _basenames(info.libraries))
    asserts.equals(env, [], _basenames(info.binding_contract))
    return analysistest.end(env)

_without_contract_test = analysistest.make(_without_contract_impl, config_settings = _LINUX)

def _with_contract_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[FlutterNativeLibraryInfo]
    asserts.equals(env, ["libasset_fixture.so"], _basenames(info.libraries))
    asserts.equals(env, ["native_library_test_contract.txt"], _basenames(info.binding_contract))
    return analysistest.end(env)

_with_contract_test = analysistest.make(_with_contract_impl, config_settings = _LINUX)

def _warning_test_impl(ctx):
    env = unittest.begin(ctx)
    label = Label("//pkg:bridge")
    asserts.equals(env, None, binding_contract_deprecation(label, []))
    asserts.equals(env, None, binding_contract_deprecation(label, None))
    message = binding_contract_deprecation(label, ["contract.txt"])
    asserts.true(env, message.startswith("WARNING: %s: `binding_contract`" % label), message)
    for part in ("deprecated", "ignored since 1.0.0", "removed in 2.0.0", "Remove the attribute"):
        asserts.true(env, part in message, "%r is missing from %r" % (part, message))
    asserts.equals(env, 1, len(message.splitlines()), "one line per target")
    return unittest.end(env)

_warning_test = unittest.make(_warning_test_impl)

def native_library_test_suite(name):
    """Declares the `flutter_native_library` tests.

    Args:
        name: The test_suite name.
    """
    flutter_native_library(
        name = name + "_without_contract_subject",
        library = "//flutter/tests/dart_asset_fixture:asset_fixture_shared",
        tags = ["manual"],
    )
    _without_contract_test(
        name = name + "_without_contract",
        size = "small",
        target_under_test = name + "_without_contract_subject",
    )

    # The one target of the repository that still sets the deprecated
    # attribute, so its build prints the warning once.
    write_file(
        name = name + "_contract",
        out = name + "_contract.txt",
        content = ["a binding contract"],
        tags = ["manual"],
    )
    flutter_native_library(
        name = name + "_with_contract_subject",
        library = "//flutter/tests/dart_asset_fixture:asset_fixture_shared",
        binding_contract = [":" + name + "_contract"],
        tags = ["manual"],
    )
    _with_contract_test(
        name = name + "_with_contract",
        size = "small",
        target_under_test = name + "_with_contract_subject",
    )

    small_unittest_suite(name + "_warning", _warning_test)

    native.test_suite(
        name = name,
        tests = [
            name + "_without_contract",
            name + "_with_contract",
            name + "_warning",
        ],
    )
