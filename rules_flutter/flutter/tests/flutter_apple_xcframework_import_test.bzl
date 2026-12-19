"""Analysis tests for `flutter_apple_xcframework_import`.

Every case analyzes the `rules_apple` import in a macOS configuration with a
fake Xcode config, so it also runs on Linux: the provider shape for each
framework shape and linkage, the headers a consumer sees through `CcInfo`,
and the exact refusals.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_apple//apple:providers.bzl", "AppleDynamicFrameworkInfo", "AppleFrameworkImportInfo")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("@rules_swift//swift:swift.bzl", "SwiftInfo")
load("//flutter:ios.bzl", "flutter_apple_xcframework_import")

visibility(["//flutter/tests/..."])

_XCFRAMEWORK = "//flutter/tests:TinyKit.xcframework"
_FRAMEWORK = "//flutter/tests:TinyKit.framework"

_MACOS_RULES_APPLE = {
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
    "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
    "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
    str(Label("//flutter/settings:apple_backend")): "rules_apple",
}

_ImportedHeadersInfo = provider(
    doc = "Headers a consumer sees through its import's `CcInfo`.",
    fields = {
        "headers": "depset[File]: Compilation headers from the import.",
    },
)

def _consumer_impl(ctx):
    headers = []
    for dep in ctx.attr.deps:
        headers.extend(dep[CcInfo].compilation_context.headers.to_list())
    return [_ImportedHeadersInfo(headers = depset(headers))]

_consumer = rule(
    implementation = _consumer_impl,
    attrs = {
        "deps": attr.label_list(
            mandatory = True,
            providers = [CcInfo],
            doc = "Targets whose `CcInfo` headers the consumer records.",
        ),
    },
    doc = "A target that lists an Apple framework import in `deps` and records its headers.",
)

def _apple_import_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    asserts.true(
        env,
        AppleFrameworkImportInfo in tut,
        "Expected AppleFrameworkImportInfo on %s" % tut.label,
    )
    asserts.equals(
        env,
        ctx.attr.expected_dynamic,
        AppleDynamicFrameworkInfo in tut,
        "Expected AppleDynamicFrameworkInfo present = %s on %s" % (
            ctx.attr.expected_dynamic,
            tut.label,
        ),
    )
    asserts.true(env, SwiftInfo in tut, "Expected SwiftInfo on %s" % tut.label)
    paths = [h.path for h in tut[CcInfo].compilation_context.headers.to_list()]
    asserts.true(
        env,
        any([path.endswith("TinyKit.framework/Modules/module.modulemap") for path in paths]),
        "Expected TinyKit.framework/Modules/module.modulemap in CcInfo headers, got %s" % paths,
    )
    return analysistest.end(env)

_apple_import_test = analysistest.make(
    _apple_import_test_impl,
    attrs = {
        "expected_dynamic": attr.bool(mandatory = True),
    },
    config_settings = _MACOS_RULES_APPLE,
    doc = "Asserts the rules_apple import providers for one shape and linkage.",
)

def _consumer_headers_test_impl(ctx):
    env = analysistest.begin(ctx)
    tut = analysistest.target_under_test(env)
    paths = [header.path for header in tut[_ImportedHeadersInfo].headers.to_list()]
    asserts.true(
        env,
        any([path.endswith("TinyKit.framework/Headers") or path.endswith("/TinyKit.h") for path in paths]),
        "Expected the TinyKit headers in the consumer's headers, got %s" % paths,
    )
    return analysistest.end(env)

_consumer_headers_test = analysistest.make(
    _consumer_headers_test_impl,
    config_settings = _MACOS_RULES_APPLE,
    doc = "Asserts a consumer sees the imported fixture's headers through CcInfo.",
)

def _expect_failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    for expected in ctx.attr.expected_substrings:
        asserts.expect_failure(env, expected)
    return analysistest.end(env)

_expect_failure_test = analysistest.make(
    _expect_failure_test_impl,
    expect_failure = True,
    attrs = {
        "expected_substrings": attr.string_list(mandatory = True),
    },
    doc = "Asserts the target fails analysis with each expected substring.",
)

def _bad_shape_message():
    """The exact error for a label that names neither framework shape."""
    return (
        'flutter_apple_xcframework_import: "framework" must name one ' +
        ".xcframework or .framework directory, got " +
        '"//flutter/tests:not_a_framework".'
    )

def _bad_linkage_message():
    """The exact error for a linkage besides static and dynamic."""
    return 'flutter_apple_xcframework_import: "linkage" must be "static" or "dynamic", got "fat".'

def _dynamic_error_message(attribute):
    """The exact rules_apple error for an argument a dynamic import cannot carry.

    Args:
        attribute: The offending attribute name.

    Returns:
        The message text.
    """
    return (
        'flutter_apple_xcframework_import: linkage "dynamic" cannot carry "%s". ' +
        "The rules_apple dynamic imports take neither alwayslink nor an SDK framework " +
        'or dylib list; use linkage = "static", or link them from the target that ' +
        "depends on this one."
    ) % attribute

def _declare_imports(name):
    """Declare the imports of each shape and linkage, and the consumer cases.

    Args:
        name: Prefix for the targets.

    Returns:
        The test target names.
    """
    tests = []
    flutter_apple_xcframework_import(
        name = name + "_xcframework_static",
        framework = _XCFRAMEWORK,
    )
    flutter_apple_xcframework_import(
        name = name + "_xcframework_dynamic",
        framework = _XCFRAMEWORK,
        linkage = "dynamic",
    )
    flutter_apple_xcframework_import(
        name = name + "_framework_static",
        framework = _FRAMEWORK,
    )
    flutter_apple_xcframework_import(
        name = name + "_framework_dynamic",
        framework = _FRAMEWORK,
        linkage = "dynamic",
    )

    for shape in ("xcframework", "framework"):
        consumer = "%s_%s_consumer" % (name, shape)
        _consumer(
            name = consumer,
            deps = [":%s_%s_static" % (name, shape)],
            tags = ["manual"],
        )
        test = consumer + "_test"
        _consumer_headers_test(
            name = test,
            target_under_test = ":" + consumer,
        )
        tests.append(test)
    return tests

def _declare_rules_apple_tests(name):
    """Declare the `rules_apple` provider cases, which also run on Linux.

    Args:
        name: Prefix for the targets.

    Returns:
        The test target names.
    """
    tests = []
    for shape in ("xcframework", "framework"):
        for linkage in ("static", "dynamic"):
            target = "%s_%s_%s" % (name, shape, linkage)
            test = target + "_test"
            _apple_import_test(
                name = test,
                target_under_test = ":" + target,
                expected_dynamic = linkage == "dynamic",
            )
            tests.append(test)
    return tests

def _declare_failure_test(name, target, message):
    """Declare one exact-message analysis failure case.

    Args:
        name: Test target name.
        target: Target expected to fail analysis.
        message: The exact substring the failure must contain.
    """
    _expect_failure_test(
        name = name,
        target_under_test = target,
        expected_substrings = [message],
    )

def _declare_error_tests(name):
    """Declare the exact-message analysis failure cases.

    Args:
        name: Prefix for the targets.

    Returns:
        The test target names.
    """
    flutter_apple_xcframework_import(
        name = name + "_bad_shape",
        framework = "//flutter/tests:not_a_framework",
    )
    flutter_apple_xcframework_import(
        name = name + "_bad_linkage",
        framework = _XCFRAMEWORK,
        linkage = "fat",
    )
    flutter_apple_xcframework_import(
        name = name + "_dynamic_alwayslink",
        framework = _XCFRAMEWORK,
        linkage = "dynamic",
        alwayslink = True,
    )
    flutter_apple_xcframework_import(
        name = name + "_dynamic_sdk_frameworks",
        framework = _FRAMEWORK,
        linkage = "dynamic",
        sdk_frameworks = ["UIKit"],
    )
    _declare_failure_test(
        name = name + "_bad_shape_test",
        target = ":" + name + "_bad_shape",
        message = _bad_shape_message(),
    )
    _declare_failure_test(
        name = name + "_bad_linkage_test",
        target = ":" + name + "_bad_linkage",
        message = _bad_linkage_message(),
    )
    _declare_failure_test(
        name = name + "_dynamic_alwayslink_test",
        target = ":" + name + "_dynamic_alwayslink",
        message = _dynamic_error_message("alwayslink"),
    )
    _declare_failure_test(
        name = name + "_dynamic_sdk_frameworks_test",
        target = ":" + name + "_dynamic_sdk_frameworks",
        message = _dynamic_error_message("sdk_frameworks"),
    )
    return [
        name + "_bad_shape_test",
        name + "_bad_linkage_test",
        name + "_dynamic_alwayslink_test",
        name + "_dynamic_sdk_frameworks_test",
    ]

def flutter_apple_xcframework_import_test_suite(name):
    """Declare the analysis tests for `flutter_apple_xcframework_import`.

    Args:
        name: Prefix for the targets and name of the aggregate test suite.
    """
    tests = _declare_imports(name)
    tests.extend(_declare_rules_apple_tests(name))
    tests.extend(_declare_error_tests(name))
    native.test_suite(
        name = name,
        tests = tests,
    )
