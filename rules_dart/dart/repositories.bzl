"""Declare runtime dependencies

These are needed for local dev, and users must install them as well.
See https://docs.bazel.build/versions/main/skylark/deploying.html#dependencies
"""

load("//dart:toolchain.bzl", _declare_dart_sdk_toolchains = "declare_dart_sdk_toolchains")
load("//dart/private:sdk_repo.bzl", "dart_cross_sdk_repo", "dart_sdk_repo")
load(
    "//dart/private:toolchains_repo.bzl",
    "CROSS_TARGETS",
    "PLATFORMS",
    "TARGET_PLATFORMS",
    "resolve_cross_sdk_artifacts",
    "toolchains_repo",
)
load("//dart/private:versions.bzl", "TOOL_VERSIONS")

visibility("public")

declare_dart_sdk_toolchains = _declare_dart_sdk_toolchains

########
# Remaining content of the file is only used to support toolchains.
########

def _check(rule, attribute, value, values):
    if value not in values:
        fail("%s: invalid value in '%s': has to be one of %s instead of '%s'" % (
            rule,
            attribute,
            ", ".join(["'%s'" % v for v in values]),
            value,
        ))

def dart_repositories(name, dart_version, platform, cross_repo_prefix = "", prebuilt_tools_repo = ""):
    """Fetches the Dart SDK for a given version and platform.

    The rule gets its checksum as an attribute and loads no SDK table, so a
    release that lists a new SDK version leaves the SDKs already fetched.

    Args:
        name: the repository's name.
        dart_version: The Dart SDK version to download (e.g. `3.14.1`). Must be a version listed in `versions.bzl`.
        platform: The host platform whose SDK this repository downloads (e.g. `macos-arm64`, `linux-x64`). Must match
            a key in `PLATFORMS`: cross-only targets have no SDK of their own, so they are not valid here.
        cross_repo_prefix: Apparent repository name prefix for the `dart_cross_repositories` instances associated
            with this host SDK. Defaults to `name`.
        prebuilt_tools_repo: The name of the repository holding a release's prebuilt tools for this version and
            platform (see `//dart/private:prebuilt_tools.bzl`), made by the same extension; empty to build them from
            source.
    """
    _check("dart_repositories", "dart_version", dart_version, TOOL_VERSIONS.keys())
    _check("dart_repositories", "platform", platform, PLATFORMS.keys())

    # Cross-compilation toolchain targets for this SDK. These reuse this host
    # SDK's `dart` binary and pull the target-specific `gen_snapshot` and
    # `dartaotruntime` from the companion `dart_cross_repositories` repo.
    cross_targets = {}
    for target_platform in CROSS_TARGETS.get(platform, []):
        artifacts = resolve_cross_sdk_artifacts(dart_version, platform, target_platform)
        cross_repo = "%s_cross_%s" % (cross_repo_prefix or name, target_platform)
        cross_targets[target_platform] = [
            TARGET_PLATFORMS[target_platform].dart_os,
            TARGET_PLATFORMS[target_platform].dart_arch,
            "@%s//:%s" % (cross_repo, artifacts.gen_snapshot_filename),
            "@%s//:%s" % (cross_repo, artifacts.dartaotruntime_filename),
        ]
    dart_sdk_repo(
        name = name,
        cross_targets = cross_targets,
        dart_version = dart_version,
        platform = platform,
        prebuilt_tools_repo = prebuilt_tools_repo,
        sha256 = TOOL_VERSIONS[dart_version][platform],
    )

def dart_cross_repositories(name, dart_version, host_platform, target_platform):
    """Fetches the cross-compilation SDK artifacts (gen_snapshot and dartaotruntime) of one pair of platforms.

    Args:
        name: the repository's name.
        dart_version: The Dart SDK version to download (e.g. `3.14.1`). Must be a version listed in `versions.bzl`.
        host_platform: The host platform where compilation runs (e.g. `linux-x64`).
        target_platform: The cross-compilation target platform (e.g. `linux-riscv64`).
    """
    _check("dart_cross_repositories", "dart_version", dart_version, TOOL_VERSIONS.keys())
    artifacts = resolve_cross_sdk_artifacts(dart_version, host_platform, target_platform)
    dart_cross_sdk_repo(
        name = name,
        dartaotruntime = artifacts.dartaotruntime_filename,
        dartaotruntime_sha256 = artifacts.dartaotruntime_sha256,
        dartaotruntime_url = artifacts.dartaotruntime_url,
        gen_snapshot = artifacts.gen_snapshot_filename,
        gen_snapshot_sha256 = artifacts.gen_snapshot_sha256,
        gen_snapshot_url = artifacts.gen_snapshot_url,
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
        dart_repositories(
            name = host_repo_name,
            platform = platform,
            cross_repo_prefix = host_repo_name,
            prebuilt_tools_repo = prebuilt_tools_repos.get(kwargs.get("dart_version", ""), {}).get(platform, ""),
            **kwargs
        )
        for target_platform in CROSS_TARGETS.get(platform, []):
            dart_cross_repositories(
                name = "%s_cross_%s" % (host_repo_name, target_platform),
                host_platform = platform,
                target_platform = target_platform,
                **kwargs
            )
        for version in TOOL_VERSIONS.keys():
            ver_repo_name = "%s_%s_%s" % (name, version.replace(".", "_"), platform)
            dart_repositories(
                name = ver_repo_name,
                platform = platform,
                dart_version = version,
                cross_repo_prefix = ver_repo_name,
                prebuilt_tools_repo = prebuilt_tools_repos.get(version, {}).get(platform, ""),
            )
            for target_platform in CROSS_TARGETS.get(platform, []):
                dart_cross_repositories(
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
