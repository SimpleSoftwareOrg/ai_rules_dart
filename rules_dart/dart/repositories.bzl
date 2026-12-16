# Internal to rules_flutter. No promise; may change in any release.

"""Declare runtime dependencies

These are needed for local dev, and users must install them as well.
See https://docs.bazel.build/versions/main/skylark/deploying.html#dependencies
"""

load("//dart:toolchain.bzl", _declare_dart_sdk_toolchains = "declare_dart_sdk_toolchains")
load("//dart/private:platforms.bzl", "CROSS_TARGETS", "PLATFORMS", "TARGET_PLATFORMS")
load("//dart/private:sdk_repo.bzl", "dart_cross_sdk_repo", "dart_sdk_repo")
load("//dart/private:toolchains_repo.bzl", "resolve_cross_sdk_artifacts", "toolchains_repo")
load("//dart/private:versions.bzl", "TOOL_VERSIONS")

visibility(["//dart/..."])

declare_dart_sdk_toolchains = _declare_dart_sdk_toolchains

def _format_allowed(allowed):
    """Formats allowed attribute values like Bazel's `values = [...]` error."""
    quoted = ["'%s'" % v for v in allowed]
    if len(quoted) == 1:
        return quoted[0]
    if len(quoted) == 2:
        return "%s or %s" % (quoted[0], quoted[1])
    return "%s, or %s" % (", ".join(quoted[:-1]), quoted[-1])

def _validate_allowed(caller, repo_name, attr_name, value, allowed):
    """Fails with Bazel's `values` error message when `value` is not in `allowed`."""
    if value not in allowed:
        fail(
            "in call to '%s' with name '%s', the value for attribute '%s' has to be one of %s instead of '%s'" % (
                caller,
                repo_name,
                attr_name,
                _format_allowed(allowed),
                value,
            ),
        )

def resolve_sdk_repo_args(name, dart_version, platform, cross_repo_prefix = "", prebuilt_tools_repo = ""):
    """Validates `dart_repositories` arguments and resolves `dart_sdk_repo` attributes.

    Args:
      name: Unique name of the created Dart SDK repository (for example, `dart_linux-x64`).
      dart_version: The Dart SDK version to download (e.g. `3.14.1`). Must be a
        version listed in `versions.bzl`.
      platform: The host platform whose SDK this repository downloads (e.g.
        `macos-arm64`, `linux-x64`). Must match a key in `PLATFORMS`.
      cross_repo_prefix: Apparent repository name prefix for the
        `dart_cross_repositories` instances associated with this host SDK.
      prebuilt_tools_repo: The name of the repository holding a release's prebuilt
        tools for this version and platform; empty to build them from source.

    Returns:
      Dict of keyword arguments ready to pass to `dart_sdk_repo`.
    """
    _validate_allowed("dart_repositories", name, "dart_version", dart_version, TOOL_VERSIONS.keys())
    _validate_allowed("dart_repositories", name, "platform", platform, PLATFORMS.keys())

    url = "https://storage.googleapis.com/dart-archive/channels/stable/release/{version}/sdk/dartsdk-{platform}-release.zip".format(
        version = dart_version,
        platform = platform,
    )
    sha256 = TOOL_VERSIONS[dart_version][platform]

    cross_targets = []
    for target_platform in CROSS_TARGETS.get(platform, []):
        artifacts = resolve_cross_sdk_artifacts(dart_version, platform, target_platform)
        cross_targets.append([
            target_platform,
            TARGET_PLATFORMS[target_platform].dart_os,
            TARGET_PLATFORMS[target_platform].dart_arch,
            artifacts.gen_snapshot_filename,
            artifacts.dartaotruntime_filename,
        ])

    return dict(
        name = name,
        dart_version = dart_version,
        platform = platform,
        url = url,
        sha256 = sha256,
        cross_repo_prefix = cross_repo_prefix,
        prebuilt_tools_repo = prebuilt_tools_repo,
        cross_targets = json.encode(cross_targets),
    )

def resolve_cross_sdk_repo_args(name, dart_version, host_platform, target_platform):
    """Validates `dart_cross_repositories` arguments and resolves `dart_cross_sdk_repo` attributes.

    Args:
      name: Unique name of the created cross-compilation SDK artifacts repository.
      dart_version: The Dart SDK version to download (e.g. `3.14.1`). Must be a
        version listed in `versions.bzl`.
      host_platform: The host platform where compilation runs (e.g. `linux-x64`).
      target_platform: The cross-compilation target platform (e.g. `linux-riscv64`).

    Returns:
      Dict of keyword arguments ready to pass to `dart_cross_sdk_repo`.
    """
    _validate_allowed("dart_cross_repositories", name, "dart_version", dart_version, TOOL_VERSIONS.keys())
    _validate_allowed("dart_cross_repositories", name, "host_platform", host_platform, PLATFORMS.keys())
    _validate_allowed("dart_cross_repositories", name, "target_platform", target_platform, TARGET_PLATFORMS.keys())

    artifacts = resolve_cross_sdk_artifacts(
        dart_version = dart_version,
        exec_platform = host_platform,
        target_platform = target_platform,
    )
    return dict(
        name = name,
        gen_snapshot_url = artifacts.gen_snapshot_url,
        gen_snapshot_filename = artifacts.gen_snapshot_filename,
        gen_snapshot_sha256 = artifacts.gen_snapshot_sha256,
        dartaotruntime_url = artifacts.dartaotruntime_url,
        dartaotruntime_filename = artifacts.dartaotruntime_filename,
        dartaotruntime_sha256 = artifacts.dartaotruntime_sha256,
    )

def dart_repositories(name, dart_version, platform, cross_repo_prefix = "", prebuilt_tools_repo = ""):
    """Fetch the Dart SDK for a given version and platform.

    Args:
      name: Unique name of the created Dart SDK repository (for example, `dart_linux-x64`).
      dart_version: The Dart SDK version to download (e.g. `3.14.1`). Must be a
        version listed in `versions.bzl`.
      platform: The host platform whose SDK this repository downloads (e.g.
        `macos-arm64`, `linux-x64`). Must match a key in `PLATFORMS` —
        cross-only targets have no SDK of their own, so they are not valid here.
      cross_repo_prefix: Apparent repository name prefix for the
        `dart_cross_repositories` instances associated with this host SDK.
      prebuilt_tools_repo: The name of the repository holding a release's prebuilt
        tools for this version and platform (see `//dart/private:prebuilt_tools.bzl`),
        made by the same extension; empty to build them from source.
    """
    dart_sdk_repo(**resolve_sdk_repo_args(
        name = name,
        dart_version = dart_version,
        platform = platform,
        cross_repo_prefix = cross_repo_prefix,
        prebuilt_tools_repo = prebuilt_tools_repo,
    ))

def dart_cross_repositories(name, dart_version, host_platform, target_platform):
    """Fetch the cross-compilation SDK artifacts (gen_snapshot and dartaotruntime) for a given version, host platform, and target platform.

    Args:
      name: Unique name of the created cross-compilation SDK artifacts repository.
      dart_version: The Dart SDK version to download (e.g. `3.14.1`). Must be a
        version listed in `versions.bzl`.
      host_platform: The host platform where compilation runs (e.g. `linux-x64`).
      target_platform: The cross-compilation target platform (e.g. `linux-riscv64`).
    """
    dart_cross_sdk_repo(**resolve_cross_sdk_repo_args(
        name = name,
        dart_version = dart_version,
        host_platform = host_platform,
        target_platform = target_platform,
    ))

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
