"""Declare runtime dependencies

These are needed for local dev, and users must install them as well.
See https://docs.bazel.build/versions/main/skylark/deploying.html#dependencies
"""

load("//dart:toolchain.bzl", _declare_dart_sdk_toolchains = "declare_dart_sdk_toolchains")
load("//dart/private:module_compiler_repo.bzl", _dart_module_compiler_sources = "dart_module_compiler_sources")
load("//dart/private:prebuilt_tools.bzl", "ALL_SNAPSHOT_TOOLS")
load(
    "//dart/private:sdk_repo.bzl",
    "dart_cross_sdk_repo",
    "dart_sdk_repo",
    "fetch_cross_sdk",
    "fetch_sdk",
)
load(
    "//dart/private:toolchains_repo.bzl",
    "CROSS_TARGETS",
    "PLATFORMS",
    "TARGET_PLATFORMS",
    "resolve_cross_sdk_artifacts",
    "resolve_sdk_artifacts",
    "toolchains_repo",
)
load("//dart/private:versions.bzl", "TOOL_VERSIONS")

visibility("public")

declare_dart_sdk_toolchains = _declare_dart_sdk_toolchains

# Experimental. The source closure of the module compiler of a Dart SDK version that
# `MODULE_COMPILER_SOURCES` does not list, from a row the caller gives; its
# `:sources` goes to `declare_dart_sdk_toolchains(module_compiler_sources = ...)`.
dart_module_compiler_sources = _dart_module_compiler_sources

########
# Remaining content of the file is only used to support toolchains.
########
_DOC = "Fetch the Dart SDK for a given version and platform"
_ATTRS = {
    "cross_repo_prefix": attr.string(
        doc = "Apparent repository name prefix for the `dart_cross_repositories` instances associated with this host SDK.",
        default = "",
    ),
    "dart_version": attr.string(
        doc = "The Dart SDK version to download (e.g. `3.14.1`). Must be a version listed in `versions.bzl`.",
        mandatory = True,
        values = TOOL_VERSIONS.keys(),
    ),
    "prebuilt_tools_repo": attr.string(
        doc = "The name of the repository holding a release's prebuilt tools for this version and platform (see `//dart/private:prebuilt_tools.bzl`), made by the same extension; empty to build them from source.",
        default = "",
    ),
    "platform": attr.string(
        doc = "The host platform whose SDK this repository downloads (e.g. " +
              "`macos-arm64`, `linux-x64`). Must match a key in `PLATFORMS` — " +
              "cross-only targets have no SDK of their own, so they are not " +
              "valid here.",
        mandatory = True,
        values = PLATFORMS.keys(),
    ),
}

def _dart_sdk_repo_impl(repository_ctx):
    version = repository_ctx.attr.dart_version
    platform = repository_ctx.attr.platform
    artifacts = resolve_sdk_artifacts(version, platform)
    fetch_sdk(
        repository_ctx,
        version = version,
        platform = platform,
        url = artifacts.url,
        sha256 = artifacts.sha256,
        cross_targets = artifacts.cross_targets,
        cross_prefix = repository_ctx.attr.cross_repo_prefix or repository_ctx.attr.name.split("+")[-1],
        prebuilt_tools_repo = repository_ctx.attr.prebuilt_tools_repo,
        # rules_dart's archives come from the release of its table: they
        # carry every tool of the set.
        prebuilt_snapshot_tools = ALL_SNAPSHOT_TOOLS,
    )
    return repository_ctx.repo_metadata(reproducible = True)

dart_repositories = repository_rule(
    _dart_sdk_repo_impl,
    doc = _DOC,
    attrs = _ATTRS,
)

_CROSS_DOC = "Fetch the cross-compilation SDK artifacts (gen_snapshot and dartaotruntime) for a given version, host platform, and target platform"
_CROSS_ATTRS = {
    "dart_version": attr.string(
        doc = "The Dart SDK version to download (e.g. `3.14.1`). Must be a version listed in `versions.bzl`.",
        mandatory = True,
        values = TOOL_VERSIONS.keys(),
    ),
    "host_platform": attr.string(
        doc = "The host platform where compilation runs (e.g. `linux-x64`).",
        mandatory = True,
        values = PLATFORMS.keys(),
    ),
    "target_platform": attr.string(
        doc = "The cross-compilation target platform (e.g. `linux-riscv64`).",
        mandatory = True,
        values = TARGET_PLATFORMS.keys(),
    ),
}

def _dart_cross_sdk_repo_impl(repository_ctx):
    artifacts = resolve_cross_sdk_artifacts(
        dart_version = repository_ctx.attr.dart_version,
        exec_platform = repository_ctx.attr.host_platform,
        target_platform = repository_ctx.attr.target_platform,
    )
    fetch_cross_sdk(
        repository_ctx,
        gen_snapshot_url = artifacts.gen_snapshot_url,
        gen_snapshot_filename = artifacts.gen_snapshot_filename,
        gen_snapshot_sha256 = artifacts.gen_snapshot_sha256,
        dartaotruntime_url = artifacts.dartaotruntime_url,
        dartaotruntime_filename = artifacts.dartaotruntime_filename,
        dartaotruntime_sha256 = artifacts.dartaotruntime_sha256,
    )
    return repository_ctx.repo_metadata(reproducible = True)

dart_cross_repositories = repository_rule(
    _dart_cross_sdk_repo_impl,
    doc = _CROSS_DOC,
    attrs = _CROSS_ATTRS,
)

def _check_version(rule, name, dart_version):
    # The message of Bazel's `values` check on the public rules' `dart_version`.
    if dart_version not in TOOL_VERSIONS:
        allowed = ["'%s'" % v for v in TOOL_VERSIONS.keys()]
        if len(allowed) > 1:
            allowed = allowed[:-1] + ["or " + allowed[-1]]
        fail("in call to '%s' repo rule with name '%s', the value for attribute 'dart_version' has to be one of %s instead of '%s'" % (
            rule,
            name,
            ", ".join(allowed),
            dart_version,
        ))

def _sdk_repo(name, platform, cross_repo_prefix, prebuilt_tools_repo, **kwargs):
    # `dart_repositories` through a rule that does not load `versions.bzl`, so a
    # new SDK version fetches no SDK that did not change (#790). Arguments the
    # leaf rule does not take go to the public rule, as before.
    if kwargs.keys() != ["dart_version"]:
        dart_repositories(name = name, platform = platform, cross_repo_prefix = cross_repo_prefix, prebuilt_tools_repo = prebuilt_tools_repo, **kwargs)
        return
    dart_version = kwargs["dart_version"]
    _check_version("dart_repositories", name, dart_version)
    artifacts = resolve_sdk_artifacts(dart_version, platform)
    dart_sdk_repo(
        name = name,
        dart_version = dart_version,
        platform = platform,
        url = artifacts.url,
        sha256 = artifacts.sha256,
        cross_targets = json.encode(artifacts.cross_targets),
        cross_repo_prefix = cross_repo_prefix,
        prebuilt_tools_repo = prebuilt_tools_repo,
        prebuilt_snapshot_tools = ALL_SNAPSHOT_TOOLS,
    )

def _cross_sdk_repo(name, host_platform, target_platform, **kwargs):
    # `dart_cross_repositories` through a rule that does not load `versions.bzl`.
    if kwargs.keys() != ["dart_version"]:
        dart_cross_repositories(name = name, host_platform = host_platform, target_platform = target_platform, **kwargs)
        return
    dart_version = kwargs["dart_version"]
    _check_version("dart_cross_repositories", name, dart_version)
    artifacts = resolve_cross_sdk_artifacts(dart_version, host_platform, target_platform)
    dart_cross_sdk_repo(
        name = name,
        gen_snapshot_url = artifacts.gen_snapshot_url,
        gen_snapshot_filename = artifacts.gen_snapshot_filename,
        gen_snapshot_sha256 = artifacts.gen_snapshot_sha256,
        dartaotruntime_url = artifacts.dartaotruntime_url,
        dartaotruntime_filename = artifacts.dartaotruntime_filename,
        dartaotruntime_sha256 = artifacts.dartaotruntime_sha256,
    )

def dart_register_toolchains(name, prebuilt_tools_repos = {}, **kwargs):
    """Convenience macro for setting up Dart SDK repositories.

    - create a repository for each built-in platform like "dart_linux_x64"
    - create a repository for each cross-compilation (host, target) pair
    - create a repository exposing toolchains for each platform like "dart_toolchains"
    Users can avoid this macro and do these steps themselves, if they want more control.

    Args:
        name: base name for all created repos, like "dart"
        prebuilt_tools_repos: `{version: {platform: repository name}}` of a
            release's prebuilt tools; an SDK repository without an entry
            builds its module compiler and tools from source.
        **kwargs: passed to each dart_repositories call
    """
    for platform in PLATFORMS.keys():
        host_repo_name = name + "_" + platform
        _sdk_repo(
            name = host_repo_name,
            platform = platform,
            cross_repo_prefix = host_repo_name,
            prebuilt_tools_repo = prebuilt_tools_repos.get(kwargs.get("dart_version", ""), {}).get(platform, ""),
            **kwargs
        )
        for target_platform in CROSS_TARGETS.get(platform, []):
            _cross_sdk_repo(
                name = "%s_cross_%s" % (host_repo_name, target_platform),
                host_platform = platform,
                target_platform = target_platform,
                **kwargs
            )
        for version in TOOL_VERSIONS.keys():
            ver_repo_name = "%s_%s_%s" % (name, version.replace(".", "_"), platform)
            _sdk_repo(
                name = ver_repo_name,
                platform = platform,
                dart_version = version,
                cross_repo_prefix = ver_repo_name,
                prebuilt_tools_repo = prebuilt_tools_repos.get(version, {}).get(platform, ""),
            )
            for target_platform in CROSS_TARGETS.get(platform, []):
                _cross_sdk_repo(
                    name = "%s_cross_%s" % (ver_repo_name, target_platform),
                    host_platform = platform,
                    target_platform = target_platform,
                    dart_version = version,
                )

    toolchains_repo(
        name = name + "_toolchains",
        user_repository_name = name,
        versions = list(TOOL_VERSIONS.keys()),
        default_version = kwargs.get("dart_version", ""),
    )
