"""Declare runtime dependencies.

These are needed for local dev, and users must install them as well.
See https://docs.bazel.build/versions/main/skylark/deploying.html#dependencies
"""

load("//flutter/private:android_headless_runtime_repo.bzl", "android_headless_runtime_repo")
load(
    "//flutter/private:artifact_urls.bzl",
    "android_engine_artifact_path",
    "dart_sdk_artifact_path",
    "desktop_engine_artifact_path",
    "gen_snapshot_cross_artifact_path",
    "host_artifacts_path",
    "ios_engine_artifact_path",
    "require_sha256",
)
load("//flutter/private:chrome_headless_shell_repo.bzl", "chrome_headless_shell_repo")
load(
    "//flutter/private:engine_artifacts_repo.bzl",
    _ANDROID_ENGINE_JAR_ARCHS = "ANDROID_ENGINE_JAR_ARCHS",
    _dartdev_patch_vm_files = "dartdev_patch_vm_files",
    _flutter_engine_artifacts = "flutter_engine_artifacts",
    _flutter_font_subset_repo = "flutter_font_subset_repo",
    _flutter_host_tools_release_repo = "flutter_host_tools_release_repo",
    _flutter_material_fonts_repo = "flutter_material_fonts_repo",
    _flutter_patched_sdk_product_repo = "flutter_patched_sdk_product_repo",
    _profile_gen_snapshot_path = "profile_gen_snapshot_path",
)
load(
    "//flutter/private:engine_helpers.bzl",
    "PLATFORM_PREFIX_TO_OS",
    "cpp_client_wrapper_artifact_path",
    "engine_arch_for_os",
    "engine_filegroup_for_os",
    "gen_snapshot_host_platform",
)
load("//flutter/private:flutter_android_engine_repo.bzl", "flutter_android_engine_repo")
load("//flutter/private:flutter_cross_repo.bzl", "flutter_cross_compilation_repo")
load("//flutter/private:flutter_desktop_cross_repo.bzl", "flutter_desktop_cross_repo")
load("//flutter/private:flutter_desktop_engine_repo.bzl", "flutter_desktop_engine_repo")
load("//flutter/private:flutter_dev_root_repo.bzl", "flutter_dev_root_repo")
load("//flutter/private:flutter_ios_engine_repo.bzl", "flutter_ios_engine_repos")
load("//flutter/private:flutter_linux_sysroot_repo.bzl", "flutter_linux_sysroot_repo")
load("//flutter/private:flutter_macos_engine_repo.bzl", "flutter_macos_engine_repo")
load("//flutter/private:flutter_profile_repo.bzl", "flutter_profile_repo", "local_host_profile_downloads")
load("//flutter/private:flutter_sky_engine_repo.bzl", _flutter_sky_engine_repo = "flutter_sky_engine_repo")
load("//flutter/private:flutter_web_sdk_repo.bzl", "flutter_web_sdk_repo")
load("//flutter/private:linux_headless_runtime_repo.bzl", "linux_headless_runtime_repo")
load("//flutter/private:prebuilt_tools.bzl", "DART_SNAPSHOT_TOOLS", "OPTIONAL_DART_SNAPSHOT_TOOLS")
load("//flutter/private:toolchains_repo.bzl", "CROSS_COMPILATION_PAIRS", "DESKTOP_CROSS_PAIRS", "HOST_PLATFORMS", "flutter_toolchains_repo")
load("//flutter/private:versions.bzl", "FLUTTER_VERSIONS", "LINUX_SYSROOT_CHECKSUMS", "flutter_artifact_sha256", "flutter_source_sha256", "unknown_version_message")
load("//flutter/private:xtool_darwin_sdk_repo.bzl", "validate_darwin_sdk_config", "xtool_darwin_sdk_repo")

visibility("public")

flutter_sky_engine_repo = _flutter_sky_engine_repo

flutter_engine_artifacts = _flutter_engine_artifacts
flutter_font_subset_repo = _flutter_font_subset_repo
flutter_host_tools_release_repo = _flutter_host_tools_release_repo
flutter_material_fonts_repo = _flutter_material_fonts_repo
flutter_patched_sdk_product_repo = _flutter_patched_sdk_product_repo

def _host_profile_repo(name, platform, flutter_version, engine_revision, checksums = None, engine_base_url = ""):
    """Declares the profile gen_snapshot and desktop engine for a host platform."""
    os_name = PLATFORM_PREFIX_TO_OS[platform.split("-")[0]]
    engine_path = desktop_engine_artifact_path(os_name, engine_arch_for_os(os_name, platform.split("-")[1]), "profile")
    downloads = {engine_path: "engine"}
    if os_name == "macos":
        downloads[host_artifacts_path(platform, mode = "profile")] = "host-tools"
    flutter_profile_repo(
        name = name,
        engine_revision = engine_revision,
        downloads = downloads,
        sha256s = {path: flutter_artifact_sha256(flutter_version, path, checksums) for path in downloads},
        engine_base_url = engine_base_url,
        macos_framework_dirs = ["engine"] if os_name == "macos" else [],
        build_file_content = engine_filegroup_for_os(os_name) + """
exports_files(["{gen_snapshot}"], visibility = ["//visibility:public"])
""".format(gen_snapshot = _profile_gen_snapshot_path(os_name)),
    )

def resolve_aot_gen_snapshot(name, host_platform, target_platform):
    """Returns struct(release, profile) with the target-compatible gen_snapshot labels for (host, target), or None.

    An Apple AOT snapshot (`ios-*`, `darwin-*`) may only be produced by a
    `gen_snapshot` built for the Darwin target from the pinned engine artifacts.
    Where no such binary exists for a host (Linux and Windows), returns `None`.
    Cross-OS desktop pairs also have no cross-OS AOT `gen_snapshot` and return `None`.

    Args:
      name: Base repository name prefix (e.g. `"flutter"`).
      host_platform: Host platform string (e.g. `"darwin-arm64"`, `"linux-x64"`).
      target_platform: Target platform string (e.g. `"ios-arm64"`, `"android-arm64"`).

    Returns:
      A `struct(release, profile)` of `gen_snapshot` label strings, or `None` if unsupported.
    """
    if host_platform == target_platform and host_platform in HOST_PLATFORMS:
        os_part = host_platform.split("-")[0]
        arch_part = host_platform.split("-")[1]
        os_name = PLATFORM_PREFIX_TO_OS[os_part]
        if os_part == "darwin":
            return struct(
                release = "@{}_host_tools_release_{}//:host-tools-release/gen_snapshot".format(name, host_platform),
                profile = "@{}_{}_profile//:host-tools/gen_snapshot".format(name, host_platform),
            )
        exe_suffix = ".exe" if os_part == "windows" else ""
        engine_arch = engine_arch_for_os(os_name, arch_part)
        engine_target_platform = "{}-{}".format(os_part, engine_arch)
        return struct(
            release = "@{}_desktop_engine_{}//:engine/gen_snapshot{}".format(name, engine_target_platform, exe_suffix),
            profile = "@{}_{}_profile//:engine/gen_snapshot{}".format(name, host_platform, exe_suffix),
        )

    if target_platform not in CROSS_COMPILATION_PAIRS.get(host_platform, []):
        return None

    if target_platform.startswith("ios"):
        if not host_platform.startswith("darwin"):
            return None
        if target_platform == "ios-arm64":
            return struct(
                release = "@{}_ios_engine//:gen_snapshot_arm64".format(name),
                profile = "@{}_ios_engine_profile//:gen_snapshot_arm64".format(name),
            )
        if target_platform == "ios-x64":
            return struct(
                release = "@{}_host_tools_release_darwin-x64//:host-tools-release/gen_snapshot".format(name),
                profile = "@{}_darwin-x64_profile//:host-tools/gen_snapshot".format(name),
            )
        return None

    if target_platform.startswith("android"):
        return struct(
            release = "@{}_cross_{}_{}//:gen_snapshot".format(name, host_platform, target_platform),
            profile = "@{}_cross_{}_{}_profile//:gen_snapshot".format(name, host_platform, target_platform),
        )

    return None

def _fail_on_local_path_conflict(
        flutter_version,
        engine_revision,
        source_sha256,
        material_fonts_url,
        engine_base_url,
        source_url,
        artifact_sha256s):
    """Fail when `local_path` is combined with any download parameter."""
    for label, value in (
        ("flutter_version", flutter_version),
        ("engine_revision", engine_revision),
        ("source_sha256", source_sha256),
        ("material_fonts_url", material_fonts_url),
        ("engine_base_url", engine_base_url),
        ("source_url", source_url),
    ):
        if value:
            fail((
                "flutter_register_toolchains: local_path is mutually " +
                "exclusive with downloading, but {label} is also set."
            ).format(label = label))
    if artifact_sha256s != None:
        fail("flutter_register_toolchains: local_path is mutually exclusive with downloading, but artifact_sha256s is also set.")

def _resolve_download_version(flutter_version, engine_revision, material_fonts_url, source_sha256):
    """Fill download metadata from `versions.bzl`, or fail an unknown custom version."""
    if flutter_version in FLUTTER_VERSIONS:
        stock = FLUTTER_VERSIONS[flutter_version]
        if not engine_revision:
            engine_revision = stock.engine_revision
        if not material_fonts_url:
            material_fonts_url = stock.material_fonts_url
        if not source_sha256:
            source_sha256 = flutter_source_sha256(flutter_version)
    elif not engine_revision or not source_sha256 or not material_fonts_url:
        fail(unknown_version_message(flutter_version))
    return engine_revision, material_fonts_url, source_sha256

def _register_download_shared_repos(name, config):
    """The dev-root, patched-SDK and fonts repos shared across host platforms.

    Args:
        name: Base name for Flutter repositories.
        config: Struct with `flutter_version`, `engine_revision`,
            `source_sha256`, `material_fonts_url`, `source_url`,
            `source_strip_prefix`, `engine_base_url`, and `checksums`.
    """

    # FLUTTER_ROOT-shaped tree behind `@rules_flutter//flutter:pub`. Lazily
    # fetched: nothing in a normal build references it.
    flutter_dev_root_repo(
        name = name + "_dev_root",
        flutter_version = config.flutter_version,
        engine_revision = config.engine_revision,
        sha256 = require_sha256(config.source_sha256, config.flutter_version),
        source_url = config.source_url,
        source_strip_prefix = config.source_strip_prefix,
    )

    # Lazy shared product patched SDK repo (only fetched by non-debug app/web builds).
    flutter_patched_sdk_product_repo(
        name = name + "_patched_sdk_product",
        engine_revision = config.engine_revision,
        sha256 = flutter_artifact_sha256(config.flutter_version, "flutter_patched_sdk_product.zip", config.checksums),
        engine_base_url = config.engine_base_url,
    )

    # Lazy shared material design fonts repo (only fetched when @rules_flutter//flutter:material_icons is used).
    flutter_material_fonts_repo(
        name = name + "_material_fonts",
        material_fonts_url = config.material_fonts_url,
        sha256 = flutter_artifact_sha256(config.flutter_version, "material_fonts.zip", config.checksums),
    )

def _module_compiler_pin_attrs(module_compiler_pin):
    """The `flutter_engine_artifacts` attributes of a tools pin's module compiler."""
    if module_compiler_pin == None:
        return {}
    return {
        "module_compiler_repo": module_compiler_pin.repo,
        "module_compiler_dart_version": module_compiler_pin.dart_version,
        "module_compiler_revision": module_compiler_pin.revision,
        "tools_pin": module_compiler_pin.where,
    }

def _prebuilt_snapshot_tools(prebuilt_repo):
    """The `prebuilt_snapshot_tools` of a host's `flutter_engine_artifacts`.

    An archive of this rules_flutter also carries rules_dart's optional AOT
    snapshot tools (`OPTIONAL_DART_SNAPSHOT_TOOLS`). Empty without an archive,
    and with a rules_dart that has none: such a rules_dart has no
    `prebuilt_snapshot_tools` argument either.
    """
    if not prebuilt_repo or not OPTIONAL_DART_SNAPSHOT_TOOLS:
        return []
    return DART_SNAPSHOT_TOOLS

def _register_download_host_repos(name, flutter_version, engine_revision, engine_base_url, checksums, prebuilt_tools = {}, module_compiler_pin = None):
    """Host platform repos and lazy per-host repos."""
    for platform, host_meta in HOST_PLATFORMS.items():
        sysroot_repo_name = ""
        if host_meta.os == "linux":
            sysroot_repo_name = name + "_linux_sysroot_" + host_meta.arch
        flutter_engine_artifacts(
            name = name + "_" + platform,
            flutter_version = flutter_version,
            engine_revision = engine_revision,
            dart_sdk_sha256 = flutter_artifact_sha256(flutter_version, dart_sdk_artifact_path(platform), checksums),
            host_tools_sha256 = flutter_artifact_sha256(flutter_version, host_artifacts_path(platform), checksums),
            patched_sdk_sha256 = flutter_artifact_sha256(flutter_version, "flutter_patched_sdk.zip", checksums),
            engine_base_url = engine_base_url,
            platform = platform,
            sysroot_repo_name = sysroot_repo_name,
            user_repository_name = name,
            profile_repo_name = name + "_" + platform + "_profile",
            patch_vm_files = _dartdev_patch_vm_files(name),
            prebuilt_tools_repo = prebuilt_tools.get(platform, ""),
            prebuilt_snapshot_tools = _prebuilt_snapshot_tools(prebuilt_tools.get(platform, "")),
            **_module_compiler_pin_attrs(module_compiler_pin)
        )
        _host_profile_repo(
            name = name + "_" + platform + "_profile",
            platform = platform,
            flutter_version = flutter_version,
            engine_revision = engine_revision,
            checksums = checksums,
            engine_base_url = engine_base_url,
        )

        font_subset_path = "{platform}/font-subset.zip".format(platform = platform)
        flutter_font_subset_repo(
            name = name + "_font_subset_" + platform,
            engine_revision = engine_revision,
            platform = platform,
            sha256 = flutter_artifact_sha256(flutter_version, font_subset_path, checksums),
            engine_base_url = engine_base_url,
        )

        if host_meta.os == "macos":
            release_tools_path = host_artifacts_path(platform, mode = "release")
            flutter_host_tools_release_repo(
                name = name + "_host_tools_release_" + platform,
                engine_revision = engine_revision,
                platform = platform,
                sha256 = flutter_artifact_sha256(flutter_version, release_tools_path, checksums),
                engine_base_url = engine_base_url,
            )

def _register_download_cross_repos(name, flutter_version, engine_revision, engine_base_url, checksums):
    """Registers the cross-compilation repos for each host and target platform pair.

    Args:
        name: The base repository name shared by the registered repos.
        flutter_version: The Flutter SDK version the engine artifacts belong to.
        engine_revision: The engine revision whose artifacts are downloaded.
        engine_base_url: The base URL the engine artifacts are fetched from.
        checksums: Optional checksum table that overrides the recorded one, mainly for tests.
    """
    for host_platform, targets in CROSS_COMPILATION_PAIRS.items():
        for target_platform in targets:
            gen_snapshot_sha256 = ""
            gen_snapshot_label = ""
            profile_gen_snapshot_label = ""
            aot_labels = resolve_aot_gen_snapshot(name, host_platform, target_platform)

            if target_platform.startswith("ios"):
                if aot_labels != None:
                    gen_snapshot_label = aot_labels.release
                    profile_gen_snapshot_label = aot_labels.profile
            else:
                artifact_host = gen_snapshot_host_platform(host_platform)
                gen_snapshot_path = gen_snapshot_cross_artifact_path(target_platform, "release", artifact_host)
                gen_snapshot_sha256 = flutter_artifact_sha256(flutter_version, gen_snapshot_path, checksums)
                profile_repo = name + "_cross_" + host_platform + "_" + target_platform + "_profile"
                profile_gen_snapshot_path = gen_snapshot_cross_artifact_path(target_platform, "profile", artifact_host)
                flutter_profile_repo(
                    name = profile_repo,
                    engine_revision = engine_revision,
                    downloads = {profile_gen_snapshot_path: ""},
                    sha256s = {
                        profile_gen_snapshot_path: flutter_artifact_sha256(
                            flutter_version,
                            profile_gen_snapshot_path,
                            checksums,
                        ),
                    },
                    engine_base_url = engine_base_url,
                    build_file_content = 'exports_files(["gen_snapshot"], visibility = ["//visibility:public"])\n',
                )
                profile_gen_snapshot_label = aot_labels.profile

            flutter_cross_compilation_repo(
                name = name + "_cross_" + host_platform + "_" + target_platform,
                flutter_version = flutter_version,
                engine_revision = engine_revision,
                host_platform = host_platform,
                target_platform = target_platform,
                host_repo_name = name + "_" + host_platform,
                gen_snapshot_sha256 = gen_snapshot_sha256,
                gen_snapshot_label = gen_snapshot_label,
                profile_gen_snapshot_label = profile_gen_snapshot_label,
                engine_base_url = engine_base_url,
            )

def _register_sysroot_repos(name):
    """Linux sysroot repos, one per architecture shared across hosts.

    Version-independent downloads, declared identically in both modes; only
    fetched when a Linux desktop build is attempted.
    """

    # Collect all Linux architectures from both host platforms and desktop cross targets.
    _ARCH_TO_DEB = {"x64": "amd64", "arm64": "arm64"}
    linux_sysroot_arches = {}
    for _platform, host_meta in HOST_PLATFORMS.items():
        if host_meta.os == "linux":
            linux_sysroot_arches[host_meta.arch] = True
    for _hp, desktop_targets in DESKTOP_CROSS_PAIRS.items():
        for target_platform in desktop_targets:
            if target_platform.startswith("linux-"):
                linux_sysroot_arches[target_platform.split("-")[1]] = True
    for arch in linux_sysroot_arches.keys():
        deb_arch = _ARCH_TO_DEB.get(arch)
        if not deb_arch:
            continue
        flutter_linux_sysroot_repo(
            name = name + "_linux_sysroot_" + arch,
            target_arch = arch,
            sha256 = LINUX_SYSROOT_CHECKSUMS[deb_arch],
        )

def _collect_desktop_engine_targets():
    """The unique desktop engine target platforms across hosts and cross pairs."""
    desktop_engine_targets = []
    desktop_engine_seen = {}
    for platform, host_meta in HOST_PLATFORMS.items():
        os_prefix = platform.split("-")[0]
        engine_arch = engine_arch_for_os(host_meta.os, host_meta.arch)
        target_key = "{}-{}".format(os_prefix, engine_arch)
        if target_key not in desktop_engine_seen:
            desktop_engine_seen[target_key] = True
            desktop_engine_targets.append(target_key)
    for _host_platform, desktop_targets in DESKTOP_CROSS_PAIRS.items():
        for target_platform in desktop_targets:
            os_prefix = target_platform.split("-")[0]
            target_os = PLATFORM_PREFIX_TO_OS[os_prefix]
            engine_arch = engine_arch_for_os(target_os, target_platform.split("-")[1])
            target_key = "{}-{}".format(os_prefix, engine_arch)
            if target_key not in desktop_engine_seen:
                desktop_engine_seen[target_key] = True
                desktop_engine_targets.append(target_key)
    return desktop_engine_targets

def flutter_register_toolchains(
        name,
        flutter_version = "",
        engine_revision = "",
        source_sha256 = "",
        material_fonts_url = "",
        artifact_sha256s = None,
        engine_base_url = "",
        source_url = "",
        source_strip_prefix = "",
        local_path = "",
        flutter_constraints = None,
        darwin_sdk_path = "",
        darwin_sdk_url = "",
        darwin_sdk_sha256 = "",
        darwin_sdk_swift_toolchain_path = "",
        darwin_sdk_llvm_tool_repos = None,
        prebuilt_tools = {},
        module_compiler_pin = None):
    """Convenience macro for setting up Flutter SDK repositories.

    Creates a repository for each host platform, lazy artifact repos,
    cross-compilation repos, and a toolchains alias repository.

    A stock release needs only `flutter_version`: every checksum and URL is
    resolved out of `versions.bzl`. A custom `flutter.version` registration
    passes its resolved metadata explicitly (`engine_revision`,
    `source_sha256`, `material_fonts_url`, `artifact_sha256s`, and the URL
    overrides); a checksum the merged table does not carry fails the fetch
    naming the artifact and the version. `local_path` sources every
    repository out of a pre-extracted SDK instead of the network and is
    mutually exclusive with all the download parameters.

    Args:
        name: base name for all created repos, like "flutter"
        flutter_version: Flutter SDK version tag. Required unless `local_path`
            is set. Must be listed in versions.bzl unless the custom
            metadata below resolves it.
        engine_revision: Explicit engine commit hash for a custom version.
            Empty means the revision listed for `flutter_version`.
        source_sha256: Explicit checksum of the framework source tarball for
            a custom version. Empty means the checksum listed for
            `flutter_version`.
        material_fonts_url: Explicit material fonts GCS path for a custom
            version. Empty means the URL listed for `flutter_version`.
        artifact_sha256s: Explicit artifact path → sha256 table for a custom
            version (the merged table the extension builds). None means the
            stock `ARTIFACT_CHECKSUMS`.
        engine_base_url: Replacement origin for the engine revision
            directory (an enterprise build). Empty means the default GCS base.
        source_url: Replacement framework source tarball URL for a custom
            version. Empty means the default GitHub tag tarball.
        source_strip_prefix: Top-level directory `source_url` extracts to.
            Empty means the stock `flutter-{version}/` layout.
        local_path: Path to a pre-extracted Flutter SDK (bin/cache layout)
            to source every artifact from instead of the network. Mutually
            exclusive with downloading.
        flutter_constraints: pubspec.lock label → `flutter:` floor constraint,
            checked against the local SDK's own version at fetch time. Only
            meaningful with `local_path`; None (the default) means no lock
            constrains this toolchain.
        darwin_sdk_path: optional local path to xtool darwin.artifactbundle (local, non-hermetic)
        darwin_sdk_url: optional URL for xtool darwin.artifactbundle archive (hermetic; requires darwin_sdk_sha256)
        darwin_sdk_sha256: required SHA-256 checksum when darwin_sdk_url is set
        darwin_sdk_swift_toolchain_path: optional local path to Linux Swift toolchain root (local, non-hermetic)
        darwin_sdk_llvm_tool_repos: apparent names of llvm's per-host
            prebuilt-toolchain repos (see the extension); the xtool repo
            symlinks the entry matching the exec host, or nothing when empty
        prebuilt_tools: host platform → the repository of a release's
            prebuilt tools for `flutter_version` (see
            `//flutter/private:prebuilt_tools.bzl`); a host without one
            builds its tools from source
        module_compiler_pin: `struct(repo, dart_version, where)` of the
            tools pin's `module_compiler` part: the apparent name of its
            `dart_module_compiler_sources` repository, made by the same
            extension, its Dart version, and what names the pin in a
            message. None without one.
    """
    validate_darwin_sdk_config(
        path = darwin_sdk_path,
        url = darwin_sdk_url,
        sha256 = darwin_sdk_sha256,
        swift_toolchain_path = darwin_sdk_swift_toolchain_path,
    )
    darwin = struct(
        path = darwin_sdk_path,
        url = darwin_sdk_url,
        sha256 = darwin_sdk_sha256,
        swift_toolchain_path = darwin_sdk_swift_toolchain_path,
        llvm_tool_repos = darwin_sdk_llvm_tool_repos,
    )
    if local_path:
        _fail_on_local_path_conflict(
            flutter_version,
            engine_revision,
            source_sha256,
            material_fonts_url,
            engine_base_url,
            source_url,
            artifact_sha256s,
        )
        _register_local_toolchains(name, local_path, flutter_constraints = flutter_constraints or {}, module_compiler_pin = module_compiler_pin)
        _register_shared_toolchains(name, darwin)
        return
    if not flutter_version:
        fail("flutter_register_toolchains: flutter_version is required when local_path is not set.")
    engine_revision, material_fonts_url, source_sha256 = _resolve_download_version(
        flutter_version,
        engine_revision,
        material_fonts_url,
        source_sha256,
    )

    # `artifact_sha256s` is a single-version table (artifact path → sha256
    # for `flutter_version`); wrap it so the lookups below keep reading a
    # version-keyed table. None keeps the stock ARTIFACT_CHECKSUMS.
    checksums = {flutter_version: artifact_sha256s} if artifact_sha256s != None else None

    _register_download_shared_repos(name, struct(
        flutter_version = flutter_version,
        engine_revision = engine_revision,
        source_sha256 = source_sha256,
        material_fonts_url = material_fonts_url,
        source_url = source_url,
        source_strip_prefix = source_strip_prefix,
        engine_base_url = engine_base_url,
        checksums = checksums,
    ))
    _register_download_host_repos(name, flutter_version, engine_revision, engine_base_url, checksums, prebuilt_tools, module_compiler_pin)
    _register_download_cross_repos(name, flutter_version, engine_revision, engine_base_url, checksums)

    # Linux sysroot repos (one per architecture, shared across hosts).
    # These are lazy — only fetched when a Linux desktop build is attempted.
    _register_sysroot_repos(name)

    # Desktop engine repos (one per unique target platform and mode, shared across
    # native and cross desktop builds). Each repo is fetched lazily only when a
    # desktop build for that platform and compilation mode is analyzed.
    _register_download_desktop_engine_repos(
        name,
        flutter_version,
        engine_revision,
        engine_base_url,
        checksums,
    )
    _register_download_desktop_cross_repos(name, flutter_version, engine_revision)
    _register_download_web_sky_repos(name, flutter_version, engine_revision, engine_base_url, checksums)
    _register_download_android_repos(name, flutter_version, engine_revision, engine_base_url, checksums)
    _register_download_ios_macos_repos(name, engine_revision, flutter_version, engine_base_url, checksums)

    _register_shared_toolchains(name, darwin)

def _register_download_desktop_engine_repos(
        name,
        flutter_version,
        engine_revision,
        engine_base_url,
        checksums):
    """Release and debug desktop engine repos, one pair per target platform."""
    for target_platform in _collect_desktop_engine_targets():
        target_os = PLATFORM_PREFIX_TO_OS[target_platform.split("-")[0]]
        engine_arch = engine_arch_for_os(target_os, target_platform.split("-")[1])
        cpp_wrapper_sha256 = ""
        if target_os == "windows":
            cpp_wrapper_path = cpp_client_wrapper_artifact_path(engine_arch)
            cpp_wrapper_sha256 = flutter_artifact_sha256(flutter_version, cpp_wrapper_path, checksums)

        # Release engine (AOT — used in default/opt mode, and provides release gen_snapshot on Linux/Windows).
        engine_path = desktop_engine_artifact_path(target_os, engine_arch, "release")
        flutter_desktop_engine_repo(
            name = name + "_desktop_engine_" + target_platform,
            engine_revision = engine_revision,
            target_os = target_os,
            target_arch = engine_arch,
            sha256 = flutter_artifact_sha256(flutter_version, engine_path, checksums),
            cpp_client_wrapper_sha256 = cpp_wrapper_sha256,
            engine_base_url = engine_base_url,
        )

        # Debug engine (JIT — used with -c dbg).
        engine_debug_path = desktop_engine_artifact_path(target_os, engine_arch, "debug")
        flutter_desktop_engine_repo(
            name = name + "_desktop_engine_" + target_platform + "_debug",
            engine_revision = engine_revision,
            target_os = target_os,
            target_arch = engine_arch,
            mode = "debug",
            sha256 = flutter_artifact_sha256(flutter_version, engine_debug_path, checksums),
            cpp_client_wrapper_sha256 = cpp_wrapper_sha256,
            engine_base_url = engine_base_url,
        )

def _desktop_cross_repo_names(name, target_platform):
    """Derives the repository names a desktop cross toolchain needs from its target platform.

    Both the download and the local cross-toolchain registrations compute
    these names the same way; they live here so the derivation exists once.

    Args:
        name: Base name for Flutter repositories.
        target_platform: Desktop target platform string (e.g. `"linux-x64"`).

    Returns:
        A struct with `sysroot_repo_name` (empty for non-Linux targets),
        `engine_target_key`, and `engine_debug_repo_name`.
    """
    sysroot_repo_name = ""
    if target_platform.startswith("linux-"):
        sysroot_repo_name = name + "_linux_sysroot_" + target_platform.split("-")[1]

    os_prefix = target_platform.split("-")[0]
    engine_arch = engine_arch_for_os(PLATFORM_PREFIX_TO_OS[os_prefix], target_platform.split("-")[1])
    engine_target_key = "{}-{}".format(os_prefix, engine_arch)

    return struct(
        sysroot_repo_name = sysroot_repo_name,
        engine_target_key = engine_target_key,
        engine_debug_repo_name = name + "_desktop_engine_" + engine_target_key + "_debug",
    )

def _register_download_desktop_cross_repos(name, flutter_version, engine_revision):
    """Desktop cross-platform toolchain repos."""
    for host_platform, desktop_targets in DESKTOP_CROSS_PAIRS.items():
        for target_platform in desktop_targets:
            cross = _desktop_cross_repo_names(name, target_platform)

            flutter_desktop_cross_repo(
                name = name + "_desktop_cross_" + host_platform + "_" + target_platform,
                flutter_version = flutter_version,
                engine_revision = engine_revision,
                host_platform = host_platform,
                target_platform = target_platform,
                host_repo_name = name + "_" + host_platform,
                engine_repo_name = name + "_desktop_engine_" + cross.engine_target_key,
                engine_debug_repo_name = cross.engine_debug_repo_name,
                sysroot_repo_name = cross.sysroot_repo_name,
            )

def _register_download_web_sky_repos(name, flutter_version, engine_revision, engine_base_url, checksums):
    """The lazy web SDK and sky_engine repos."""

    # Web SDK repo (lazy — only downloaded when web targets are built).
    flutter_web_sdk_repo(
        name = name + "_web_sdk",
        engine_revision = engine_revision,
        flutter_version = flutter_version,
        sha256 = flutter_artifact_sha256(flutter_version, "flutter-web-sdk.zip", checksums),
        engine_base_url = engine_base_url,
        user_repository_name = name,
        host_sdks = {
            "@{}_{}//:dart-sdk/lib/libraries.json".format(name, host): host
            for host in HOST_PLATFORMS
        },
    )

    # sky_engine (lazy — only fetched when Flutter code is analyzed). Nothing
    # in a build references it: the compiler gets Flutter's `dart:` libraries
    # as kernel out of the patched SDK, and only the analyzer needs them as
    # sources.
    flutter_sky_engine_repo(
        name = name + "_sky_engine",
        engine_revision = engine_revision,
        sha256 = flutter_artifact_sha256(flutter_version, "sky_engine.zip", checksums),
        engine_base_url = engine_base_url,
    )

def _register_download_android_repos(name, flutter_version, engine_revision, engine_base_url, checksums):
    """Android engine jar repos (lazy — the release `flutter.jar` of each ABI, for `flutter_android_aar`)."""
    android_engine_repos_created = {}
    for _host_platform, targets in CROSS_COMPILATION_PAIRS.items():
        for target_platform in targets:
            if not target_platform.startswith("android-"):
                continue
            android_arch = target_platform.split("-")[1]
            if android_arch in android_engine_repos_created or android_arch not in _ANDROID_ENGINE_JAR_ARCHS:
                continue
            android_engine_repos_created[android_arch] = True

            flutter_android_engine_repo(
                name = name + "_android_engine_" + android_arch,
                engine_revision = engine_revision,
                engine_base_url = engine_base_url,
                android_arch = android_arch,
                release_sha256 = flutter_artifact_sha256(
                    flutter_version,
                    android_engine_artifact_path(android_arch, "release"),
                    checksums,
                ),
            )

def _register_download_ios_macos_repos(name, engine_revision, flutter_version, engine_base_url, checksums):
    """The iOS engine (release + debug + profile) and the macOS engine alias repos."""

    # iOS engine hub (lazy — only downloaded when iOS targets are built):
    # aliases to private release and debug repos, so a debug-only build never
    # fetches the release archive. Consumers keep one `flutter_ios_engine`
    # use_repo entry, matching the macOS engine alias repo.
    flutter_ios_engine_repos(
        name = name + "_ios_engine",
        engine_revision = engine_revision,
        engine_base_url = engine_base_url,
        release_sha256 = flutter_artifact_sha256(flutter_version, ios_engine_artifact_path("release"), checksums),
        debug_sha256 = flutter_artifact_sha256(flutter_version, ios_engine_artifact_path("debug"), checksums),
    )

    # The iOS profile engine and its gen_snapshot, apart so only a profile
    # build fetches them. Device only: Flutter publishes no profile engine for
    # the simulator (the archive's simulator slice is the debug build).
    ios_profile_path = ios_engine_artifact_path("profile")
    flutter_profile_repo(
        name = name + "_ios_engine_profile",
        engine_revision = engine_revision,
        engine_base_url = engine_base_url,
        downloads = {ios_profile_path: ""},
        sha256s = {ios_profile_path: flutter_artifact_sha256(flutter_version, ios_profile_path, checksums)},
        build_file_content = """filegroup(
    name = "Flutter_xcframework",
    srcs = glob(["Flutter.xcframework/**"]),
    visibility = ["//visibility:public"],
)

exports_files(["gen_snapshot_arm64"], visibility = ["//visibility:public"])
""",
    )

    # macOS engine alias repo — stable name that delegates to the host
    # platform's engine_library (FlutterMacOS.framework).
    flutter_macos_engine_repo(
        name = name + "_macos_engine",
        user_repository_name = name,
    )

def _register_shared_toolchains(name, darwin):
    """Declares the version-independent repositories behind every toolchain.

    Neither the xtool Darwin SDK, the headless test runtimes, nor the
    toolchains alias repo touches Flutter's bytes, so downloading and local
    toolchains share them verbatim.

    Args:
        name: base name for all created repos, like "flutter"
        darwin: `struct(path, url, sha256, swift_toolchain_path, llvm_tool_repos)`:
            `path` is the optional local path to xtool darwin.artifactbundle (local, non-hermetic),
            `url` the optional URL for xtool darwin.artifactbundle archive (hermetic; requires `sha256`),
            `sha256` the required SHA-256 checksum when `url` is set,
            `swift_toolchain_path` the optional local path to Linux Swift toolchain root (local, non-hermetic),
            `llvm_tool_repos` the apparent names of llvm's per-host
            prebuilt-toolchain repos (see the extension); the xtool repo
            symlinks the entry matching the exec host, or nothing when empty
    """

    # xtool Darwin SDK and Linux -> Darwin C++/Swift cross-toolchains repo.
    xtool_darwin_sdk_repo(
        name = name + "_xtool_darwin_sdk",
        path = darwin.path,
        url = darwin.url,
        sha256 = darwin.sha256,
        swift_toolchain_path = darwin.swift_toolchain_path,
        llvm_tool_repos = darwin.llvm_tool_repos or [],
    )

    # Hermetic Chrome for Testing headless shell and runtime libraries (lazy —
    # only fetched when a web flutter_integration_test is built).
    chrome_headless_shell_repo(
        name = name + "_chrome_headless_shell",
    )

    # Hermetic Linux virtual display (Xvfb) and GTK/Mesa runtime libraries
    # (lazy — only fetched when a linux flutter_integration_test is built).
    linux_headless_runtime_repo(
        name = name + "_linux_headless_runtime",
    )

    # Hermetic Android headless emulator, platform-tools (adb), system image,
    # and runtime libraries (lazy — only fetched when an android
    # flutter_integration_test is built).
    android_headless_runtime_repo(
        name = name + "_android_headless_runtime",
    )

    flutter_toolchains_repo(
        name = name + "_toolchains",
        user_repository_name = name,
    )

def _register_local_shared_repos(name, local_path):
    """The dev-root, patched-SDK and fonts repos sourced from the local SDK."""

    # FLUTTER_ROOT-shaped tree behind `@rules_flutter//flutter:pub`.
    flutter_dev_root_repo(
        name = name + "_dev_root",
        flutter_version = "",
        local_path = local_path,
    )

    # Shared product patched SDK repo.
    flutter_patched_sdk_product_repo(
        name = name + "_patched_sdk_product",
        engine_revision = "",
        sha256 = "",
        local_path = local_path,
    )

    # Shared material design fonts repo.
    flutter_material_fonts_repo(
        name = name + "_material_fonts",
        material_fonts_url = "",
        sha256 = "",
        local_path = local_path,
    )

def _register_local_host_repos(name, local_path, flutter_constraints, module_compiler_pin = None):
    """Host platform repos and lazy per-host repos sourced from the local SDK."""
    for platform, host_meta in HOST_PLATFORMS.items():
        sysroot_repo_name = ""
        if host_meta.os == "linux":
            sysroot_repo_name = name + "_linux_sysroot_" + host_meta.arch
        flutter_engine_artifacts(
            name = name + "_" + platform,
            platform = platform,
            sysroot_repo_name = sysroot_repo_name,
            user_repository_name = name,
            profile_repo_name = name + "_" + platform + "_profile",
            local_path = local_path,
            flutter_constraints = flutter_constraints,
            patch_vm_files = _dartdev_patch_vm_files(name),
            **_module_compiler_pin_attrs(module_compiler_pin)
        )

        host_profile_downloads, host_profile_framework_dirs, host_os_name = local_host_profile_downloads(platform)
        flutter_profile_repo(
            name = name + "_" + platform + "_profile",
            engine_revision = "",
            downloads = host_profile_downloads,
            macos_framework_dirs = host_profile_framework_dirs,
            build_file_content = engine_filegroup_for_os(host_os_name) + """
exports_files(["{gen_snapshot}"], visibility = ["//visibility:public"])
""".format(gen_snapshot = _profile_gen_snapshot_path(host_os_name)),
            local_path = local_path,
        )

        flutter_font_subset_repo(
            name = name + "_font_subset_" + platform,
            engine_revision = "",
            platform = platform,
            sha256 = "",
            local_path = local_path,
        )

        if host_meta.os == "macos":
            flutter_host_tools_release_repo(
                name = name + "_host_tools_release_" + platform,
                engine_revision = "",
                platform = platform,
                sha256 = "",
                local_path = local_path,
            )

def _register_local_cross_repos(name, local_path):
    """Cross-compilation repos with gen_snapshot linked from the SDK engine cache."""

    # The local fetch links each target's gen_snapshot out of the SDK's
    # engine cache; iOS targets reference the iOS engine repo's binary
    # through labels, exactly as download mode does.
    for host_platform, targets in CROSS_COMPILATION_PAIRS.items():
        for target_platform in targets:
            gen_snapshot_label = ""
            profile_gen_snapshot_label = ""
            aot_labels = resolve_aot_gen_snapshot(name, host_platform, target_platform)
            if target_platform.startswith("ios"):
                if aot_labels != None:
                    gen_snapshot_label = aot_labels.release
                    profile_gen_snapshot_label = aot_labels.profile
            elif aot_labels != None:
                profile_gen_snapshot_label = aot_labels.profile
            flutter_cross_compilation_repo(
                name = name + "_cross_" + host_platform + "_" + target_platform,
                flutter_version = "",
                engine_revision = "",
                host_platform = host_platform,
                target_platform = target_platform,
                host_repo_name = name + "_" + host_platform,
                gen_snapshot_label = gen_snapshot_label,
                profile_gen_snapshot_label = profile_gen_snapshot_label,
                local_path = local_path,
            )
            if not target_platform.startswith("ios"):
                artifact_host = gen_snapshot_host_platform(host_platform)
                profile_gen_snapshot_path = gen_snapshot_cross_artifact_path(target_platform, "profile", artifact_host)
                flutter_profile_repo(
                    name = name + "_cross_" + host_platform + "_" + target_platform + "_profile",
                    engine_revision = "",
                    downloads = {profile_gen_snapshot_path: ""},
                    build_file_content = 'exports_files(["gen_snapshot"], visibility = ["//visibility:public"])\n',
                    local_path = local_path,
                )

def _register_local_desktop_engine_repos(name, local_path, desktop_engine_targets):
    """Release and debug desktop engine repos sourced from the local SDK."""
    for target_platform in desktop_engine_targets:
        target_os = PLATFORM_PREFIX_TO_OS[target_platform.split("-")[0]]
        engine_arch = engine_arch_for_os(target_os, target_platform.split("-")[1])
        for mode in ("release", "debug"):
            suffix = "" if mode == "release" else "_debug"
            flutter_desktop_engine_repo(
                name = name + "_desktop_engine_" + target_platform + suffix,
                engine_revision = "",
                target_os = target_os,
                target_arch = engine_arch,
                mode = mode,
                sha256 = "",
                local_path = local_path,
            )

def _register_local_desktop_cross_repos(name, local_path):
    """Desktop cross-platform toolchain repos (download nothing)."""

    # The version stamps are read out of the local SDK at fetch time.
    for host_platform, desktop_targets in DESKTOP_CROSS_PAIRS.items():
        for target_platform in desktop_targets:
            cross = _desktop_cross_repo_names(name, target_platform)

            flutter_desktop_cross_repo(
                name = name + "_desktop_cross_" + host_platform + "_" + target_platform,
                flutter_version = "",
                engine_revision = "",
                host_platform = host_platform,
                target_platform = target_platform,
                host_repo_name = name + "_" + host_platform,
                engine_repo_name = name + "_desktop_engine_" + cross.engine_target_key,
                engine_debug_repo_name = cross.engine_debug_repo_name,
                sysroot_repo_name = cross.sysroot_repo_name,
                local_path = local_path,
            )

def _register_local_web_sky_repos(name, local_path):
    """The web SDK and sky_engine repos sourced from the local SDK."""
    flutter_web_sdk_repo(
        name = name + "_web_sdk",
        engine_revision = "",
        user_repository_name = name,
        host_sdks = {
            "@{}_{}//:dart-sdk/lib/libraries.json".format(name, host): host
            for host in HOST_PLATFORMS
        },
        local_path = local_path,
    )

    flutter_sky_engine_repo(
        name = name + "_sky_engine",
        engine_revision = "",
        local_path = local_path,
    )

def _register_local_android_repos(name, local_path):
    """Android engine jar repos (the release `flutter.jar` of each ABI)."""
    android_engine_repos_created = {}
    for _host_platform, targets in CROSS_COMPILATION_PAIRS.items():
        for target_platform in targets:
            if not target_platform.startswith("android-"):
                continue
            android_arch = target_platform.split("-")[1]
            if android_arch in android_engine_repos_created or android_arch not in _ANDROID_ENGINE_JAR_ARCHS:
                continue
            android_engine_repos_created[android_arch] = True

            flutter_android_engine_repo(
                name = name + "_android_engine_" + android_arch,
                engine_revision = "",
                android_arch = android_arch,
                local_path = local_path,
            )

def _register_local_ios_macos_repos(name, local_path):
    """The iOS engine (release + debug + profile) and macOS alias repos."""
    flutter_ios_engine_repos(
        name = name + "_ios_engine",
        engine_revision = "",
        local_path = local_path,
    )
    ios_profile_path = ios_engine_artifact_path("profile")
    flutter_profile_repo(
        name = name + "_ios_engine_profile",
        engine_revision = "",
        downloads = {ios_profile_path: ""},
        build_file_content = """filegroup(
    name = "Flutter_xcframework",
    srcs = glob(["Flutter.xcframework/**"]),
    visibility = ["//visibility:public"],
)

exports_files(["gen_snapshot_arm64"], visibility = ["//visibility:public"])
""",
        local_path = local_path,
    )

    flutter_macos_engine_repo(
        name = name + "_macos_engine",
        user_repository_name = name,
    )

def _register_local_toolchains(name, local_path, flutter_constraints = {}, module_compiler_pin = None):
    """Sets up Flutter SDK repositories out of a pre-extracted local SDK.

    Declares the same repository names as the download mode, so consumers
    switch modes without touching `use_repo` lists. Every repository rule
    sources its files out of the SDK's `bin/cache` layout instead of the
    network; nothing declared here fetches from storage.googleapis.com (or
    anywhere else — the headless test runtimes and sysroots below are the
    only network fetches left, and they are not Flutter SDK bytes).

    Args:
        name: base name for all created repos, like "flutter"
        local_path: path to the pre-extracted Flutter SDK, as passed to
            `flutter.toolchain(local_path = ...)`.
        flutter_constraints: pubspec.lock label → `flutter:` floor constraint,
            checked against the local SDK's own version at fetch time by each
            host platform repo.
        module_compiler_pin: see `flutter_register_toolchains`.
    """

    _register_local_shared_repos(name, local_path)
    _register_local_host_repos(name, local_path, flutter_constraints, module_compiler_pin)
    _register_local_cross_repos(name, local_path)

    # Desktop engine repos (release and debug per target platform).
    _register_local_desktop_engine_repos(name, local_path, _collect_desktop_engine_targets())

    # Linux sysroot repos (one per architecture, shared across hosts).
    # Version-independent downloads, declared identically in both modes; only
    # fetched when a Linux desktop build is attempted.
    _register_sysroot_repos(name)

    # Desktop cross-platform toolchain repos (download nothing; the version
    # stamps are read out of the local SDK at fetch time).
    _register_local_desktop_cross_repos(name, local_path)

    # Web SDK repo.
    # sky_engine.
    _register_local_web_sky_repos(name, local_path)

    # Android engine repos (release + debug per ABI, profile apart).
    _register_local_android_repos(name, local_path)

    # iOS engine repo (release + debug) and its profile repo.
    # macOS engine alias repo.
    _register_local_ios_macos_repos(name, local_path)
