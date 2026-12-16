"""Unit and analysis tests for `//dart:repositories.bzl`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//dart:repositories.bzl", "resolve_cross_sdk_repo_args", "resolve_sdk_repo_args")
load("//dart/private:platforms.bzl", "CROSS_TARGETS", "PLATFORMS", "TARGET_PLATFORMS")
load("//dart/private:versions.bzl", "CROSS_DARTAOTRUNTIME_VERSIONS", "CROSS_GEN_SNAPSHOT_VERSIONS", "TOOL_VERSIONS")
load(":small_suite.bzl", "small_unittest_suite")

visibility(["//dart/..."])

def _resolve_sdk_repo_args_test_impl(ctx):
    env = unittest.begin(ctx)
    version = TOOL_VERSIONS.keys()[0]
    platform = "linux-x64"
    args = resolve_sdk_repo_args(
        name = "dart_" + platform,
        dart_version = version,
        platform = platform,
        cross_repo_prefix = "dart_" + platform,
        prebuilt_tools_repo = "rules_dart_tools",
    )
    asserts.equals(env, "dart_" + platform, args["name"])
    asserts.equals(env, version, args["dart_version"])
    asserts.equals(env, platform, args["platform"])
    asserts.equals(env, TOOL_VERSIONS[version][platform], args["sha256"])
    asserts.equals(
        env,
        "https://storage.googleapis.com/dart-archive/channels/stable/release/%s/sdk/dartsdk-%s-release.zip" % (version, platform),
        args["url"],
    )
    asserts.equals(env, "dart_" + platform, args["cross_repo_prefix"])
    asserts.equals(env, "rules_dart_tools", args["prebuilt_tools_repo"])

    decoded = json.decode(args["cross_targets"])
    expected_targets = CROSS_TARGETS[platform]
    asserts.equals(env, len(expected_targets), len(decoded))
    for i, target in enumerate(expected_targets):
        asserts.equals(env, target, decoded[i][0])
        asserts.equals(env, TARGET_PLATFORMS[target].dart_os, decoded[i][1])
        asserts.equals(env, TARGET_PLATFORMS[target].dart_arch, decoded[i][2])
    return unittest.end(env)

def _resolve_cross_sdk_repo_args_test_impl(ctx):
    env = unittest.begin(ctx)
    version = TOOL_VERSIONS.keys()[0]
    host = "linux-x64"
    target = "linux-arm64"
    args = resolve_cross_sdk_repo_args(
        name = "dart_linux-x64_cross_linux-arm64",
        dart_version = version,
        host_platform = host,
        target_platform = target,
    )
    asserts.equals(env, "dart_linux-x64_cross_linux-arm64", args["name"])
    asserts.equals(env, "gen_snapshot_linux_x64_linux_arm64", args["gen_snapshot_filename"])
    asserts.equals(env, CROSS_GEN_SNAPSHOT_VERSIONS[version]["linux-x64_linux-arm64"], args["gen_snapshot_sha256"])
    asserts.equals(env, "dartaotruntime_linux_arm64", args["dartaotruntime_filename"])
    asserts.equals(env, CROSS_DARTAOTRUNTIME_VERSIONS[version][target], args["dartaotruntime_sha256"])
    return unittest.end(env)

def _repo_args_probe_impl(ctx):
    if ctx.attr.kind == "sdk":
        resolve_sdk_repo_args(
            name = ctx.attr.repo_name,
            dart_version = ctx.attr.dart_version,
            platform = ctx.attr.platform,
        )
    else:
        resolve_cross_sdk_repo_args(
            name = ctx.attr.repo_name,
            dart_version = ctx.attr.dart_version,
            host_platform = ctx.attr.platform,
            target_platform = ctx.attr.target_platform,
        )
    return [DefaultInfo()]

_repo_args_probe = rule(
    implementation = _repo_args_probe_impl,
    attrs = {
        "kind": attr.string(default = "sdk", values = ["sdk", "cross"]),
        "repo_name": attr.string(mandatory = True),
        "dart_version": attr.string(mandatory = True),
        "platform": attr.string(mandatory = True),
        "target_platform": attr.string(default = "linux-arm64"),
    },
)

def _expect_repo_error_test_impl(ctx):
    env = analysistest.begin(ctx)
    for snippet in ctx.attr.expected_snippets:
        asserts.expect_failure(env, snippet)
    return analysistest.end(env)

_expect_repo_error_test = analysistest.make(
    _expect_repo_error_test_impl,
    expect_failure = True,
    attrs = {
        "expected_snippets": attr.string_list(mandatory = True),
    },
)

_t0_test = unittest.make(_resolve_sdk_repo_args_test_impl)
_t1_test = unittest.make(_resolve_cross_sdk_repo_args_test_impl)

def repositories_test_suite(name):
    """Registers unit and unknown-version failure tests for `//dart:repositories.bzl`.

    Args:
      name: Aggregating `test_suite` target name.
    """
    valid_version = TOOL_VERSIONS.keys()[0]
    valid_host = PLATFORMS.keys()[0]
    known_versions = ["'%s'" % v for v in TOOL_VERSIONS.keys()]

    _repo_args_probe(
        name = name + "_unknown_sdk_version_fixture",
        dart_version = "9.9.9",
        kind = "sdk",
        platform = valid_host,
        repo_name = "dart_" + valid_host,
        tags = ["manual"],
    )
    _expect_repo_error_test(
        name = name + "_unknown_sdk_version_test",
        size = "small",
        expected_snippets = [
            "in call to 'dart_repositories' with name 'dart_" + valid_host + "', the value for attribute 'dart_version' has to be one of",
            "instead of '9.9.9'",
        ] + known_versions,
        target_under_test = ":" + name + "_unknown_sdk_version_fixture",
    )

    _repo_args_probe(
        name = name + "_unknown_cross_version_fixture",
        dart_version = "9.9.9",
        kind = "cross",
        platform = "linux-x64",
        repo_name = "dart_linux-x64_cross_linux-arm64",
        tags = ["manual"],
        target_platform = "linux-arm64",
    )
    _expect_repo_error_test(
        name = name + "_unknown_cross_version_test",
        size = "small",
        expected_snippets = [
            "in call to 'dart_cross_repositories' with name 'dart_linux-x64_cross_linux-arm64', the value for attribute 'dart_version' has to be one of",
            "instead of '9.9.9'",
        ] + known_versions,
        target_under_test = ":" + name + "_unknown_cross_version_fixture",
    )

    _repo_args_probe(
        name = name + "_unknown_platform_fixture",
        dart_version = valid_version,
        kind = "sdk",
        platform = "linux-riscv64",
        repo_name = "dart_linux-riscv64",
        tags = ["manual"],
    )
    _expect_repo_error_test(
        name = name + "_unknown_platform_test",
        size = "small",
        expected_snippets = [
            "the value for attribute 'platform' has to be one of",
            "instead of 'linux-riscv64'",
        ],
        target_under_test = ":" + name + "_unknown_platform_fixture",
    )

    _repo_args_probe(
        name = name + "_unknown_target_platform_fixture",
        dart_version = valid_version,
        kind = "cross",
        platform = "linux-x64",
        repo_name = "dart_linux-x64_cross_plan9",
        tags = ["manual"],
        target_platform = "plan9-x64",
    )
    _expect_repo_error_test(
        name = name + "_unknown_target_platform_test",
        size = "small",
        expected_snippets = [
            "the value for attribute 'target_platform' has to be one of",
            "instead of 'plan9-x64'",
        ],
        target_under_test = ":" + name + "_unknown_target_platform_fixture",
    )

    small_unittest_suite(
        name + "_unit",
        _t0_test,
        _t1_test,
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_unknown_sdk_version_test",
            ":" + name + "_unknown_cross_version_test",
            ":" + name + "_unknown_platform_test",
            ":" + name + "_unknown_target_platform_test",
        ],
    )
