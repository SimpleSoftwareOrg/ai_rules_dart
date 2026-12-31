"""The repository rules that fetch a Flutter SDK's host artifacts.

Bazel fetches a repository again when a .bzl file its rule loads changes. These
rules load only what a fetch runs: no version table (the caller passes the
engine revision and every checksum) and none of the other repository rules.
`//flutter:repositories.bzl` registers them and re-exports their names.
"""

load("//flutter/private:artifact_urls.bzl", "dart_sdk_artifact_path", "engine_artifact_url", "host_artifacts_path", "require_sha256")
load("//flutter/private:download.bzl", "pinned_download_and_extract")
load("//flutter/private:engine_helpers.bzl", "PLATFORM_PREFIX_TO_OS", "WINDOWS_CPP_CLIENT_WRAPPER_FILES", "dart_binary_name", "dartaotruntime_binary_name", "engine_arch_for_os")
load(
    "//flutter/private:engine_repo_files.bzl",
    "CONST_FINDER_FILE",
    "FONT_SUBSET_BASE_FILES",
    "HOST_TOOLS_RELEASE_FILES",
    "LINUX_ENGINE_REL_FILES",
    "MACOS_ENGINE_REL_FILES",
    "MATERIAL_FONTS_FILES",
    "PATCHED_SDK_PRODUCT_FILES",
    "WINDOWS_ENGINE_COMMON_REL_FILES",
    "WINDOWS_ENGINE_RELEASE_REL_FILES",
)
load("//flutter/private:engine_support_repos.bzl", "FLUTTER_FONT_SUBSET_REPO_ATTRS", "FLUTTER_HOST_TOOLS_RELEASE_REPO_ATTRS", "FLUTTER_MATERIAL_FONTS_REPO_ATTRS", "FLUTTER_PATCHED_SDK_PRODUCT_REPO_ATTRS", "flutter_font_subset_repo_impl", "flutter_host_tools_release_repo_impl", "flutter_material_fonts_repo_impl", "flutter_patched_sdk_product_repo_impl")
load("//flutter/private:local_sdk.bzl", "host_engine_cache_dir", "link_local_dir", "read_local_sdk_version", "resolve_local_sdk_root", "stage_local_dart_sdk", "version_stamp_attrs")
load("//flutter/private:pub_lock_sdks.bzl", "version_below_lower_bound")
load("//flutter/private:repo_metadata.bzl", "download_mode_metadata")
load("//flutter/private:sdk_lines.bzl", "flutter_sdk_line")
load("//flutter/private:toolchains_repo.bzl", "HOST_PLATFORMS")
load("//flutter/private:tools_pin.bzl", "tools_pin_dart_problem", "tools_pin_revision_problem")

visibility(["//flutter/..."])

flutter_patched_sdk_product_repo = repository_rule(
    flutter_patched_sdk_product_repo_impl,
    doc = "Lazily downloads the product Flutter patched SDK (platform_strong.dill for release/profile builds).",
    attrs = FLUTTER_PATCHED_SDK_PRODUCT_REPO_ATTRS,
)

flutter_material_fonts_repo = repository_rule(
    flutter_material_fonts_repo_impl,
    doc = "Lazily downloads the Flutter material design fonts (MaterialIcons-Regular.otf).",
    attrs = FLUTTER_MATERIAL_FONTS_REPO_ATTRS,
)

flutter_font_subset_repo = repository_rule(
    flutter_font_subset_repo_impl,
    doc = "Lazily downloads font-subset tools (the font-subset binary).",
    attrs = FLUTTER_FONT_SUBSET_REPO_ATTRS,
)

flutter_host_tools_release_repo = repository_rule(
    flutter_host_tools_release_repo_impl,
    doc = "Lazily downloads macOS release host tools (gen_snapshot for AOT builds).",
    attrs = FLUTTER_HOST_TOOLS_RELEASE_REPO_ATTRS,
)

def _format_alias(name, actual):
    return """alias(
    name = "{name}",
    actual = "{actual}",
    visibility = ["//visibility:public"],
)""".format(name = name, actual = actual)

def _lazy_repo_file_aliases(os_name, exe_suffix, user_repo_name, platform, repos, const_finder = False):
    """Generates alias() targets for all files moved into lazy SDK repositories.

    Args:
        os_name: Host OS name ("macos", "linux", "windows", or other).
        exe_suffix: Executable suffix for the host platform (".exe" on Windows).
        user_repo_name: Base name for Flutter repositories.
        platform: Host platform string (e.g. `"linux-x64"`).
        repos: Struct with the lazy repository names —
            `patched_sdk_product_repo`, `font_subset_repo`,
            `material_fonts_repo`, `engine_release_repo`, and
            `engine_debug_repo`.
        const_finder: Whether the release's `font-subset.zip` ships the
            `const_finder.dart.snapshot` its icon tree shaker runs (the line's
            `icon_tree_shaker`).
    """
    blocks = []

    for path in PATCHED_SDK_PRODUCT_FILES:
        blocks.append(_format_alias(path, "@{}//:{}".format(repos.patched_sdk_product_repo, path)))

    font_subset_files = FONT_SUBSET_BASE_FILES + ["font-subset-tools/font-subset" + exe_suffix]
    if const_finder:
        font_subset_files = font_subset_files + [CONST_FINDER_FILE]
    for path in font_subset_files:
        blocks.append(_format_alias(path, "@{}//:{}".format(repos.font_subset_repo, path)))

    for path in MATERIAL_FONTS_FILES:
        blocks.append(_format_alias(path, "@{}//:{}".format(repos.material_fonts_repo, path)))

    if os_name == "macos":
        host_tools_release_repo = "{}_host_tools_release_{}".format(user_repo_name, platform)
        for path in HOST_TOOLS_RELEASE_FILES:
            blocks.append(_format_alias(path, "@{}//:{}".format(host_tools_release_repo, path)))
        release_rel = MACOS_ENGINE_REL_FILES
        debug_rel = MACOS_ENGINE_REL_FILES
    elif os_name == "linux":
        release_rel = LINUX_ENGINE_REL_FILES
        debug_rel = LINUX_ENGINE_REL_FILES
    elif os_name == "windows":
        release_rel = WINDOWS_ENGINE_RELEASE_REL_FILES
        debug_rel = WINDOWS_ENGINE_COMMON_REL_FILES
    else:
        release_rel = []
        debug_rel = []

    for rel in release_rel:
        blocks.append(_format_alias("engine/" + rel, "@{}//:engine/{}".format(repos.engine_release_repo, rel)))
    for rel in debug_rel:
        blocks.append(_format_alias("engine-debug/" + rel, "@{}//:engine/{}".format(repos.engine_debug_repo, rel)))

    if os_name == "windows":
        for path in WINDOWS_CPP_CLIENT_WRAPPER_FILES:
            blocks.append(_format_alias(path, "@{}//:{}".format(repos.engine_release_repo, path)))

    return "\n\n".join(blocks)

# The architectures with a `flutter_android_engine_<arch>` repository (the engine jar
# `flutter_android_aar` hands out). 32-bit ARM has none: an app built from its Gradle model takes
# the engine of every ABI from the pin, and only the AOT compiler of the ABI comes from these rules.
ANDROID_ENGINE_JAR_ARCHS = ["arm64", "x64"]

def validate_engine_artifacts_download_attrs(attr):
    """Validates required download-mode attributes for `flutter_engine_artifacts`.

    `flutter_engine_artifacts` does not load `versions.bzl`, so direct callers
    in download mode (without `local_path`) must pass `flutter_version`,
    `engine_revision`, and all three `*_sha256` checksums explicitly.

    Args:
        attr: The repository rule's `ctx.attr` (or test struct).

    Returns:
        `struct(ok, error)`.
    """
    flutter_version = getattr(attr, "flutter_version", "")
    if not flutter_version:
        return struct(
            ok = False,
            error = "flutter_engine_artifacts: flutter_version is required when local_path is not set.",
        )
    engine_revision = getattr(attr, "engine_revision", "")
    if not engine_revision:
        return struct(
            ok = False,
            error = (
                "flutter_engine_artifacts: no engine_revision given for Flutter " +
                flutter_version + "; flutter_register_toolchains looks it up in " +
                "flutter/private/versions.bzl, or pass engine_revision explicitly."
            ),
        )
    platform = getattr(attr, "platform", "")
    checks = (
        ("dart_sdk_sha256", dart_sdk_artifact_path(platform)),
        ("host_tools_sha256", host_artifacts_path(platform)),
        ("patched_sdk_sha256", "flutter_patched_sdk.zip"),
    )
    for attr_name, artifact_path in checks:
        if not getattr(attr, attr_name, ""):
            return struct(
                ok = False,
                error = (
                    "flutter_engine_artifacts: no {attr_name} given for {artifact_path}; " +
                    "call flutter_register_toolchains(...) to resolve checksums from " +
                    "flutter/private/versions.bzl, or pass {attr_name} explicitly."
                ).format(attr_name = attr_name, artifact_path = artifact_path),
            )
    return struct(ok = True, error = "")

def _flutter_engine_artifacts_local_impl(repository_ctx):
    """Sources the core host artifacts out of a pre-extracted local SDK.

    No network fetch happens here: every tree is a symlink into the SDK's
    `bin/cache` layout, watched so edits invalidate the repository. The
    Flutter version, engine revision and Dart SDK version all come from the
    SDK's own bytes (`flutter.version.json`, `dart-sdk/version`), never from
    a table. The generated `BUILD.bazel` is byte-identical in shape to the
    download mode's, so consumers cannot tell the difference.
    """
    platform = repository_ctx.attr.platform
    user_repo_name = repository_ctx.attr.user_repository_name or "flutter"
    sdk_root = resolve_local_sdk_root(repository_ctx, getattr(repository_ctx.attr, "local_path", ""))
    sdk_version = read_local_sdk_version(repository_ctx, sdk_root)
    flutter_version = sdk_version.flutter_version
    engine_revision = sdk_version.engine_revision
    if repository_ctx.attr.module_compiler_repo:
        local_dart_version = sdk_root.get_child("bin/cache/dart-sdk/version")
        if local_dart_version.exists:
            _check_module_compiler_pin(repository_ctx, repository_ctx.read(local_dart_version).strip(), sdk_root.get_child("bin/cache/dart-sdk"))

    # A lock resolved by a newer Flutter than the local SDK cannot compile
    # what it pins. Download mode checks the floor at extension evaluation;
    # the local SDK's version is only known at fetch time, so the host repos
    # (fetched by every build through the toolchain) check it here instead.
    for lock, constraint in repository_ctx.attr.flutter_constraints.items():
        if constraint and version_below_lower_bound(flutter_version, constraint):
            fail((
                "{lock} was resolved against a newer Flutter than the " +
                "local SDK: the lock requires flutter {constraint}, and " +
                "the local SDK is {version}.\n" +
                "Either point local_path at a newer SDK or re-resolve with " +
                "the local SDK:\n" +
                "    bazel run @rules_flutter//flutter:pub -- upgrade"
            ).format(
                lock = lock,
                constraint = constraint,
                version = flutter_version,
            ))

    # The bundled Dart SDK as a hybrid tree: every entry is a symlink into
    # the SDK except `bin/dart` and `bin/snapshots/dartdev_aot.dart.snapshot`,
    # which are repo-owned copies so the `dart` actions run loads the
    # declared, patched snapshot next to its own real path and the fetch can
    # patch it without writing through into the user's tree. When the SDK has
    # no AOT snapshot (a trimmed tree), the staging skips it and so does the
    # patch step. See stage_local_dart_sdk.
    stage_local_dart_sdk(repository_ctx, sdk_root)

    # Host tools and the debug desktop engine share one cache directory in a
    # real install (flutter_tool extracts both archives into it), which is
    # why the symlinked tree carries the desktop files alongside
    # frontend_server and gen_snapshot. The BUILD aliases below only name the
    # host tools; the desktop engine repos link their own views. The directory
    # is per host OS family, not per Bazel platform: macOS is always
    # `darwin-x64`, even on Apple Silicon.
    link_local_dir(
        repository_ctx,
        sdk_root,
        "bin/cache/artifacts/engine/" + host_engine_cache_dir(platform),
        "host-tools",
        "the host tools for " + platform,
    )

    # Linked at the debug patched SDK itself; intermediate directories are
    # created with the link.
    link_local_dir(
        repository_ctx,
        sdk_root,
        "bin/cache/artifacts/engine/common/flutter_patched_sdk",
        "patched-sdk/flutter_patched_sdk",
        "the debug Flutter patched SDK",
    )

    # The SDK's own Dart version, read from the linked bits so it cannot
    # drift from them — the same read the download mode does.
    dart_version_path = repository_ctx.path("dart-sdk/version")
    if not dart_version_path.exists:
        fail("flutter local SDK: expected bin/cache/dart-sdk/version under {} (the Dart SDK version), but it does not exist".format(
            str(getattr(repository_ctx.attr, "local_path", "")),
        ))
    dart_version = repository_ctx.read(dart_version_path).strip()

    _write_engine_artifacts_build(
        repository_ctx,
        flutter_version = flutter_version,
        engine_revision = engine_revision,
        platform = platform,
        user_repo_name = user_repo_name,
        dart_version = dart_version,
        version_stamp = version_stamp_attrs(sdk_version),
    )
    return download_mode_metadata(repository_ctx)

def _check_module_compiler_pin(repository_ctx, dart_version, dart_sdk):
    """Fails when the tools pin's module compiler is for another Dart than the SDK's.

    Checked as soon as the SDK's Dart version is known, before anything else
    of the SDK is fetched or linked: first the version, then the commit
    (`dart_sdk`'s `revision` file), so a mismatch fails at fetch, not when a
    module compiled by the wrong compiler is loaded.
    """
    if not repository_ctx.attr.module_compiler_repo:
        return
    problem = tools_pin_dart_problem(repository_ctx.attr.module_compiler_dart_version, dart_version)
    if not problem:
        revision_file = dart_sdk.get_child("revision")
        revision = repository_ctx.read(revision_file).strip() if revision_file.exists else None
        problem = tools_pin_revision_problem(repository_ctx.attr.module_compiler_revision, revision)
    if problem:
        fail("{}: {} Correct the pin's module_compiler part.".format(repository_ctx.attr.tools_pin, problem))

def _module_compiler_sources_attr(repository_ctx):
    """The `module_compiler_sources` line of the BUILD file, from the tools pin.

    Empty without a pin's `module_compiler` part. rules_dart's own row for
    the SDK's Dart version, when it has one, wins over the pin's
    (`declare_dart_sdk_toolchains`).
    """
    repo = repository_ctx.attr.module_compiler_repo
    if not repo:
        return ""
    return '    module_compiler_sources = "@{}//:sources",\n'.format(repo)

def module_pack_attr(prebuilt_repo, untracked_pack_repo):
    """The `module_pack` of the generated `flutter_toolchain`.

    `package:flutter` compiled in advance comes in two archives, and only the one of the setting in force is named, so
    that Bazel fetches no other: the tools archive has the one that tests and debug applications share.

    Args:
        prebuilt_repo: The repository of the prebuilt tools, or empty.
        untracked_pack_repo: The repository of the one without widget creation tracking, or empty.

    Returns:
        The attribute's line, or nothing without prebuilt tools.
    """
    if not prebuilt_repo:
        return ""
    return """    module_pack = select({
        "@rules_flutter//flutter/private/settings:tests_track_widget_creation": "@%s//:module_pack",
        "//conditions:default": %s,
    }),
""" % (prebuilt_repo, repr("@%s//:module_pack" % untracked_pack_repo if untracked_pack_repo else None))

def _prebuilt_snapshot_tools_attr(repository_ctx, prebuilt_repo):
    """The `prebuilt_snapshot_tools` line of the BUILD file.

    An archive of this rules_flutter also carries rules_dart's optional AOT
    snapshot tools. `//flutter:repositories.bzl` passes the archive's AOT
    snapshot tools in `prebuilt_snapshot_tools`, empty with a rules_dart that
    has no optional ones: such a rules_dart has no `prebuilt_snapshot_tools`
    argument either. Empty without an archive.
    """
    tools = repository_ctx.attr.prebuilt_snapshot_tools
    if not prebuilt_repo or not tools:
        return ""
    return "    prebuilt_snapshot_tools = {},\n".format(repr(tools))

def _flutter_engine_artifacts_impl(repository_ctx):
    """Downloads the core Flutter engine host artifacts and debug patched SDK for a given platform."""
    if getattr(repository_ctx.attr, "local_path", ""):
        return _flutter_engine_artifacts_local_impl(repository_ctx)
    validation = validate_engine_artifacts_download_attrs(repository_ctx.attr)
    if not validation.ok:
        fail(validation.error)
    flutter_version = repository_ctx.attr.flutter_version
    platform = repository_ctx.attr.platform
    user_repo_name = repository_ctx.attr.user_repository_name or "flutter"
    engine_revision = repository_ctx.attr.engine_revision
    engine_base_url = getattr(repository_ctx.attr, "engine_base_url", "")

    # 1. Download the Flutter-bundled Dart SDK for this host.
    dart_sdk_path = dart_sdk_artifact_path(platform)
    dart_sdk_sha256 = repository_ctx.attr.dart_sdk_sha256
    pinned_download_and_extract(
        repository_ctx,
        url = engine_artifact_url(engine_revision, dart_sdk_path, engine_base_url),
        sha256 = require_sha256(dart_sdk_sha256, dart_sdk_path),
        stripPrefix = "dart-sdk",
        output = "dart-sdk",
    )

    # The SDK's own version, which rules_dart's dart_toolchain needs. Read it
    # from the archive rather than a table, so it cannot drift from the bits.
    dart_version_path = repository_ctx.path("dart-sdk/version")
    if not dart_version_path.exists:
        fail("dart-sdk/version is missing from the Dart SDK archive for {}; cannot declare its Dart toolchain".format(platform))
    dart_version = repository_ctx.read(dart_version_path).strip()
    _check_module_compiler_pin(repository_ctx, dart_version, repository_ctx.path("dart-sdk"))

    # 2. Download host tools (frontend_server, flutter_tester, icudtl.dat, impellerc, debug gen_snapshot).
    host_tools_path = host_artifacts_path(platform)
    host_tools_sha256 = repository_ctx.attr.host_tools_sha256
    pinned_download_and_extract(
        repository_ctx,
        url = engine_artifact_url(engine_revision, host_tools_path, engine_base_url),
        sha256 = require_sha256(host_tools_sha256, host_tools_path),
        output = "host-tools",
    )

    # 3. Download the patched SDK (debug platform kernel dills).
    patched_sdk_sha256 = repository_ctx.attr.patched_sdk_sha256
    pinned_download_and_extract(
        repository_ctx,
        url = engine_artifact_url(engine_revision, "flutter_patched_sdk.zip", engine_base_url),
        sha256 = require_sha256(patched_sdk_sha256, "flutter_patched_sdk.zip"),
        output = "patched-sdk",
    )

    _write_engine_artifacts_build(
        repository_ctx,
        flutter_version = flutter_version,
        engine_revision = engine_revision,
        platform = platform,
        user_repo_name = user_repo_name,
        dart_version = dart_version,
    )
    return download_mode_metadata(repository_ctx)

def _fetching_host_platform(repository_ctx):
    """The `HOST_PLATFORMS` key of the machine running this fetch.

    Reads the same OS name and architecture fields Bazel uses for repository
    platform detection. An unknown OS or CPU here is a hard fetch error naming
    the machine's values: guessing would run a `dartvm` that cannot execute.

    Args:
        repository_ctx: The repository rule context.

    Returns:
        The `"<os>-<arch>"` key (e.g. `"linux-x64"`).
    """
    name = repository_ctx.os.name.lower()
    if "windows" in name:
        host_os = "windows"
    elif "linux" in name:
        host_os = "linux"
    elif "mac" in name or "darwin" in name:
        host_os = "darwin"
    else:
        fail("dartdev snapshot patch: unknown fetching host OS {!r}; update _fetching_host_platform for this machine".format(repository_ctx.os.name))
    arch = repository_ctx.os.arch.lower()
    if arch in ("aarch64", "arm64"):
        host_arch = "arm64"
    elif "64" in arch:
        host_arch = "x64"
    else:
        fail("dartdev snapshot patch: unknown fetching host CPU {!r}; update _fetching_host_platform for this machine".format(repository_ctx.os.arch))
    return "{}-{}".format(host_os, host_arch)

def _dartdev_patch_vm(repository_ctx, platform, patch_vm_files):
    """The `dartvm` that patches this repo's snapshot: a path or label.

    `platform`'s own repo runs its own `dartvm` (a same-repo relative path,
    no fetch beyond this repo). A foreign repo runs the fetching host's own
    `flutter_engine_artifacts` repo VM, by label — the label's repo is fetched
    on demand, so the four non-fetching host repos pay one extra download
    each, and nothing else fetches anything new.

    Args:
        repository_ctx: The repository rule context.
        platform: The repo's own host platform string.
        patch_vm_files: `dartvm` label → fetching-host platform dict.

    Returns:
        A same-repo relative path string, or the fetching host's `dartvm`
        label from `patch_vm_files`.
    """
    host = _fetching_host_platform(repository_ctx)
    if platform == host:
        return "dart-sdk/bin/" + dart_binary_name(platform).replace("dart", "dartvm", 1)
    for vm, vm_host in patch_vm_files.items():
        if vm_host == host:
            return vm
    fail((
        "dartdev snapshot patch: no patch VM registered for fetching " +
        "host {host} while fetching {platform}; register the host's " +
        "dartvm label in patch_vm_files"
    ).format(host = host, platform = platform))

def _patch_dartdev_snapshot(repository_ctx, platform, flutter_version):
    """Patch every x86-64 ELF `dartdev_aot` snapshot; fail closed otherwise.

    Runs `//flutter/private/dartdev_patch:patch.dart` — read by label through
    the `_dartdev_patch` attribute so the fetcher never embeds the program's
    bytes — on the snapshot with a sha256-pinned VM (never the host PATH) and
    no host Python. The patch program neutralizes
    `DartNativeAssetsBuilder.findPubspec` so it does not walk parent
    directories into `execroot/_main/pubspec.yaml` on Windows (where Bazel
    uses a SymlinkForest without sandboxing) and run `pub get` without
    `FLUTTER_ROOT`. Every x86-64 ELF snapshot is patched on every fetching
    host with byte-identical results, so all five SDK repos carry identical
    bytes; non-ELF or non-x86-64 snapshots (macOS Mach-O, arm64) are left
    untouched. A missing snapshot in download mode is a layout change and
    fails; in local mode a trimmed tree stages nothing, so the same absence
    is skipped. Any patch failure fails the fetch naming the platform, the
    Flutter version, the file, and what to update. No result is ignored.

    Args:
        repository_ctx: The repository rule context.
        platform: The repo's own host platform string.
        flutter_version: Flutter release tag, named in failure messages.
    """
    snapshot = "dart-sdk/bin/snapshots/dartdev_aot.dart.snapshot"
    snapshot_path = repository_ctx.path(snapshot)
    if not snapshot_path.exists:
        if getattr(repository_ctx.attr, "local_path", ""):
            return
        fail((
            "dartdev snapshot patch: {snapshot} is missing from the {platform} " +
            "Dart SDK archive for Flutter {version}; the archive layout " +
            "changed, update the dartdev patch for the new layout"
        ).format(snapshot = snapshot, platform = platform, version = flutter_version))
    vm_ref = _dartdev_patch_vm(repository_ctx, platform, repository_ctx.attr.patch_vm_files)
    patch = repository_ctx.path(repository_ctx.attr._dartdev_patch)
    vm = repository_ctx.path(vm_ref)
    packages = repository_ctx.path(Label("//flutter/private/dartdev_patch:empty.json"))
    result = repository_ctx.execute([str(vm), "--packages=" + str(packages), str(patch), str(snapshot_path)])
    if result.return_code == 1:
        fail((
            "dartdev snapshot patch: failed to patch {snapshot} for Flutter " +
            "{version} ({platform}): {stderr}\nUpdate " +
            "//flutter/private/dartdev_patch/patch.dart for the new " +
            "snapshot bytes"
        ).format(snapshot = snapshot, platform = platform, version = flutter_version, stderr = result.stderr.strip()))
    if result.return_code != 0:
        fail((
            "dartdev snapshot patch: the patch VM failed to start while " +
            "patching {snapshot} for Flutter {version} ({platform}): " +
            "{stderr}\nCheck the {vm} binary in the fetching host's SDK repo"
        ).format(
            snapshot = snapshot,
            platform = platform,
            version = flutter_version,
            stderr = result.stderr.strip(),
            vm = vm_ref,
        ))

def _engine_artifacts_repo_names(user_repo_name, engine_target_platform, platform):
    """The lazy engine/font repo names derived from the user repo name."""
    return (
        "{}_desktop_engine_{}".format(user_repo_name, engine_target_platform),
        "{}_desktop_engine_{}_debug".format(user_repo_name, engine_target_platform),
        "{}_patched_sdk_product".format(user_repo_name),
        "{}_font_subset_{}".format(user_repo_name, platform),
        "{}_material_fonts".format(user_repo_name),
    )

def dartdev_patch_vm_files(name):
    """`dartvm` label → fetching-host platform for the dartdev snapshot patch.

    The fetch runs the fetching host's own repo VM on every repo's snapshot;
    these labels hand each repo's `dartvm` to the other four. Each label's
    repo is fetched on demand, so only non-fetching host repos pay one extra
    download each.

    Args:
        name: Base name for Flutter repositories.

    Returns:
        A dict of `dartvm` label string → host platform string.
    """
    vm_files = {}
    for platform, host_meta in HOST_PLATFORMS.items():
        exe = ".exe" if host_meta.os == "windows" else ""
        vm_files["@{}//:dart-sdk/bin/dartvm{}".format(name + "_" + platform, exe)] = platform
    return vm_files

def _engine_library_selects(profile_repo, os_name, engine_release_repo, engine_debug_repo):
    """The `engine_library` aliases and `flutter_toolchain` select attributes."""

    # :engine_library (release) and :engine_debug_library (debug) alias the lazy
    # desktop engine repos; flutter_toolchain selects between them by build mode.
    engine_aliases = """alias(
    name = "engine_library",
    actual = "@{engine_release_repo}//:engine_library",
    visibility = ["//visibility:public"],
)

alias(
    name = "engine_debug_library",
    actual = "@{engine_debug_repo}//:engine_library",
    visibility = ["//visibility:public"],
)""".format(
        engine_release_repo = engine_release_repo,
        engine_debug_repo = engine_debug_repo,
    )

    profile_engine_select_arm = ""
    if profile_repo:
        profile_engine_select_arm = '\n        "@rules_flutter//flutter/private:profile": "@{profile_repo}//:engine_library",'.format(
            profile_repo = profile_repo,
        )
    engine_library_attr = """    engine_library = select({{
        "@rules_flutter//flutter/private:dbg": ":engine_debug_library",{profile_engine_select_arm}
        "//conditions:default": ":engine_library",
    }}),""".format(
        profile_engine_select_arm = profile_engine_select_arm,
    )
    desktop_engine_library_attr = "" if os_name == "macos" else engine_library_attr
    return engine_aliases, engine_library_attr, desktop_engine_library_attr

def _engine_snapshot_selects(
        repository_ctx,
        user_repo_name,
        platform,
        os_name,
        os_part,
        engine_release_repo,
        exe_suffix):
    """The release/profile `gen_snapshot` labels and the Linux sysroot attribute."""
    profile_repo = repository_ctx.attr.profile_repo_name

    # Release gen_snapshot path varies by platform:
    # - macOS: separate release host tools archive → @{name}_host_tools_release_{platform}//:host-tools-release/gen_snapshot
    # - Linux/Windows: bundled in the release desktop engine archive → @{engine_release_repo}//:engine/gen_snapshot[.exe]
    if os_part == "darwin":
        gen_snapshot_release_actual = "@{}_host_tools_release_{}//:host-tools-release/gen_snapshot".format(user_repo_name, platform)
    else:
        gen_snapshot_release_actual = "@{}//:engine/gen_snapshot{}".format(engine_release_repo, exe_suffix)

    # Profile mode compiles with the profile gen_snapshot and runs on the
    # profile engine, both from the lazily fetched profile repo that
    # `_host_profile_repo` declares.
    profile_gen_snapshot_select_arm = ""
    if profile_repo:
        profile_gen_snapshot_select_arm = '\n        "@rules_flutter//flutter/private:profile": "@{profile_repo}//:{profile_gen_snapshot}",'.format(
            profile_repo = profile_repo,
            profile_gen_snapshot = profile_gen_snapshot_path(os_name),
        )

    # Linux sysroot: point to the sysroot repo for hermetic GTK3 builds.
    linux_sysroot_attr = ""
    sysroot_repo_name = repository_ctx.attr.sysroot_repo_name
    if sysroot_repo_name:
        linux_sysroot_attr = '    linux_sysroot = "@{}//:sysroot_files",'.format(sysroot_repo_name)
    return gen_snapshot_release_actual, profile_gen_snapshot_select_arm, linux_sysroot_attr

def _write_engine_artifacts_build(
        repository_ctx,
        flutter_version,
        engine_revision,
        platform,
        user_repo_name,
        dart_version,
        version_stamp = ""):
    """Writes the host artifacts repo's BUILD file (shared download/local tail).

    Everything both modes need once their files are in place — the dartdev
    patch, the lazy-repo aliases, and the `flutter_toolchain` declaration —
    lives here so the two modes cannot drift apart. The patched snapshot is
    always `dart-sdk/bin/snapshots/dartdev_aot.dart.snapshot`: download mode
    patches the fetched file in place, and local mode stages a repo-owned
    copy at that path so the user's SDK tree is never written through.

    Args:
        repository_ctx: The repository rule context.
        flutter_version: Flutter release tag, for version stamping.
        engine_revision: Engine commit hash, for version stamping.
        platform: Host platform string (e.g. `"linux-x64"`).
        user_repo_name: Base name for Flutter repositories.
        dart_version: Dart SDK version string, read from the SDK's bits.
        version_stamp: The toolchain's attribute lines of what the local
            SDK's manifest says of its channel, framework commit and
            repository (`version_stamp_attrs`); "" in download mode.
    """
    os_part = platform.split("-")[0]  # "darwin", "linux", "windows"
    arch_part = platform.split("-")[1]  # "x64", "arm64"
    os_name = PLATFORM_PREFIX_TO_OS.get(os_part)
    engine_arch = engine_arch_for_os(os_name, arch_part)
    engine_target_platform = "{}-{}".format(os_part, engine_arch)

    dart_bin = dart_binary_name(platform)
    dartaotruntime_bin = dartaotruntime_binary_name(platform)
    exe_suffix = ".exe" if os_part == "windows" else ""

    _patch_dartdev_snapshot(repository_ctx, platform, flutter_version)
    const_finder = flutter_sdk_line(flutter_version).icon_tree_shaker == "const_finder"

    (
        engine_release_repo,
        engine_debug_repo,
        patched_sdk_product_repo,
        font_subset_repo,
        material_fonts_repo,
    ) = _engine_artifacts_repo_names(
        user_repo_name,
        engine_target_platform,
        platform,
    )

    lazy_file_aliases = _lazy_repo_file_aliases(
        os_name = os_name,
        exe_suffix = exe_suffix,
        user_repo_name = user_repo_name,
        platform = platform,
        repos = struct(
            patched_sdk_product_repo = patched_sdk_product_repo,
            font_subset_repo = font_subset_repo,
            material_fonts_repo = material_fonts_repo,
            engine_release_repo = engine_release_repo,
            engine_debug_repo = engine_debug_repo,
        ),
        const_finder = const_finder,
    )

    # :engine_library (release) and :engine_debug_library (debug) alias the lazy
    # desktop engine repos; flutter_toolchain selects between them by build mode.
    engine_aliases, engine_library_attr, desktop_engine_library_attr = _engine_library_selects(
        repository_ctx.attr.profile_repo_name,
        os_name,
        engine_release_repo,
        engine_debug_repo,
    )

    gen_snapshot_release_actual, profile_gen_snapshot_select_arm, linux_sysroot_attr = _engine_snapshot_selects(
        repository_ctx,
        user_repo_name,
        platform,
        os_name,
        os_part,
        engine_release_repo,
        exe_suffix,
    )

    # A release's prebuilt tools, for this version and host: the asset tool,
    # and the module compiler and rules_dart's snapshot tools, which the
    # bundled Dart SDK's toolchain carries.
    prebuilt_repo = getattr(repository_ctx.attr, "prebuilt_tools_repo", "")
    build_content = _BUILD_TEMPLATE.format(
        user_repo_name = user_repo_name,
        flutter_version = flutter_version,
        engine_revision = engine_revision,
        dart_bin = dart_bin,
        dart_version = dart_version,
        exec_compatible_with = HOST_PLATFORMS[platform].compatible_with,
        dartdev_aot_snapshot = "dart-sdk/bin/snapshots/dartdev_aot.dart.snapshot",
        dartaotruntime_bin = dartaotruntime_bin,
        engine_aliases = engine_aliases,
        engine_library_attr = engine_library_attr,
        desktop_engine_library_attr = desktop_engine_library_attr,
        gen_snapshot_release_actual = gen_snapshot_release_actual,
        profile_gen_snapshot_select_arm = profile_gen_snapshot_select_arm,
        patched_sdk_product_repo = patched_sdk_product_repo,
        lazy_file_aliases = lazy_file_aliases,
        exe_suffix = exe_suffix,
        linux_sysroot_attr = linux_sysroot_attr,
        prebuilt_tools = repr("@" + prebuilt_repo if prebuilt_repo else None),
        assets_tool_macho = repr(os_name == "macos"),
        prebuilt_assets_tool = repr("@%s//:assets_tool" % prebuilt_repo if prebuilt_repo else None),
        module_pack_attr = module_pack_attr(prebuilt_repo, getattr(repository_ctx.attr, "untracked_pack_repo", "")),
        const_finder_attr = '    const_finder = ":%s",\n' % CONST_FINDER_FILE if const_finder else "",
        module_compiler_sources_attr = _module_compiler_sources_attr(repository_ctx),
        prebuilt_snapshot_tools_attr = _prebuilt_snapshot_tools_attr(repository_ctx, prebuilt_repo),
        version_stamp_attrs = version_stamp,
    )
    repository_ctx.file("BUILD.bazel", build_content)

_BUILD_TEMPLATE = """# Generated by flutter/internal/repositories.bzl
load("@rules_dart//dart:toolchain.bzl", "declare_dart_sdk_toolchains")
load(
    "@rules_flutter//flutter:toolchain.bzl",
    "flutter_aot_toolchain",
    "flutter_desktop_engine_toolchain",
    "flutter_font_subset_toolchain",
    "flutter_product_tools_toolchain",
    "flutter_toolchain",
)
load("@rules_flutter//flutter/internal:toolchain.bzl", "flutter_assets_tool")

# The Dart SDK bundled with this Flutter release, as rules_dart's Dart toolchain.
# Flutter workspaces register it ahead of rules_dart's own SDK, so analysis,
# formatting, codegen and dart_test/dart_binary use the same Dart as the
# Flutter build steps, with trimmed compile_files, runtime_files, and
# analyze_files subsets. Native only: cross-compiling Dart keeps resolving
# to rules_dart's registration.
declare_dart_sdk_toolchains(
    version = "{dart_version}",
    dart = "dart-sdk/bin/{dart_bin}",
    exec_compatible_with = {exec_compatible_with},
    prefix = "dart-sdk/",
    sdk_root_name = "dart_sdk_files",
    prebuilt_tools = {prebuilt_tools},
{module_compiler_sources_attr}{prebuilt_snapshot_tools_attr})

filegroup(
    name = "dart_vm_files",
    srcs = glob(
        [
            "dart-sdk/bin/dart",
            "dart-sdk/bin/dart.exe",
            "dart-sdk/bin/dartvm*",
            "dart-sdk/bin/*.dll",
        ],
        allow_empty = True,
    ),
    visibility = ["//visibility:public"],
)

filegroup(
    name = "dart_pub_files",
    srcs = glob(
        [
            "dart-sdk/bin/dart",
            "dart-sdk/bin/dart.exe",
            "dart-sdk/bin/dartaotruntime",
            "dart-sdk/bin/dartaotruntime.exe",
            "dart-sdk/bin/*.dll",
            "dart-sdk/bin/snapshots/dartdev.dart.snapshot",
            "{dartdev_aot_snapshot}",
            "dart-sdk/version",
        ],
        allow_empty = True,
    ),
    visibility = ["//visibility:public"],
)

filegroup(
    name = "dart2wasm_files",
    srcs = glob(
        [
            "dart-sdk/bin/dart",
            "dart-sdk/bin/dart.exe",
            "dart-sdk/bin/dartaotruntime",
            "dart-sdk/bin/dartaotruntime.exe",
            "dart-sdk/bin/*.dll",
            "dart-sdk/bin/utils/wasm-opt",
            "dart-sdk/bin/utils/wasm-opt.exe",
            "dart-sdk/bin/snapshots/dartdev.dart.snapshot",
            "{dartdev_aot_snapshot}",
            "dart-sdk/bin/snapshots/dart2wasm*",
            "dart-sdk/lib/_internal/dart2wasm_platform.dill",
            "dart-sdk/lib/_internal/allowed_experiments.json",
            "dart-sdk/lib/libraries.json",
            "dart-sdk/version",
        ],
        allow_empty = True,
    ),
    visibility = ["//visibility:public"],
)

filegroup(
    name = "dart2js_files",
    srcs = glob(
        [
            "dart-sdk/bin/dart",
            "dart-sdk/bin/dart.exe",
            "dart-sdk/bin/dartaotruntime",
            "dart-sdk/bin/dartaotruntime.exe",
            "dart-sdk/bin/*.dll",
            "dart-sdk/bin/snapshots/dartdev.dart.snapshot",
            "{dartdev_aot_snapshot}",
            "dart-sdk/bin/snapshots/dart2js*",
            "dart-sdk/lib/_internal/allowed_experiments.json",
            "dart-sdk/lib/libraries.json",
            "dart-sdk/version",
        ],
        allow_empty = True,
    ),
    visibility = ["//visibility:public"],
)

filegroup(
    name = "patched_sdk",
    srcs = glob(["patched-sdk/flutter_patched_sdk/**"]),
    visibility = ["//visibility:public"],
)

alias(
    name = "patched_sdk_product",
    actual = "@{patched_sdk_product_repo}//:patched_sdk_product",
    visibility = ["//visibility:public"],
)

{lazy_file_aliases}

alias(
    name = "gen_snapshot_release",
    actual = "{gen_snapshot_release_actual}",
    visibility = ["//visibility:public"],
)

exports_files(glob(["**"]), visibility = ["//visibility:public"])

filegroup(
    name = "shader_lib_files",
    srcs = glob(["host-tools/shader_lib/**"]),
    visibility = ["//visibility:public"],
)

{engine_aliases}

# The asset tool of this release: the Flutter tool's own asset, licence, web
# bootstrap and gen-l10n code, compiled against this release's flutter_tools
# by the bundled Dart SDK.
flutter_assets_tool(
    name = "assets_tool",
    exec_compatible_with = {exec_compatible_with},
    compile_files = ":compile_files",
    dart = "dart-sdk/bin/{dart_bin}",
    macho = {assets_tool_macho},
    prebuilt = {prebuilt_assets_tool},
    sources = "@{user_repo_name}_assets_tool//:sources",
    version = "{flutter_version}",
    visibility = ["//visibility:public"],
)

flutter_toolchain(
    name = "flutter_toolchain",
    exec_compatible_with = {exec_compatible_with},
{const_finder_attr}    dart = "dart-sdk/bin/{dart_bin}",
    dart_sdk = ":dart_sdk_files",
    dart_vm_files = ":dart_vm_files",
    dart_pub_files = ":dart_pub_files",
    dart2wasm_files = ":dart2wasm_files",
    dart2js_files = ":dart2js_files",
    dartaotruntime = "dart-sdk/bin/{dartaotruntime_bin}",
    dart_toolchain = ":dart_toolchain",
    assets_tool = ":assets_tool",
{module_pack_attr}{engine_library_attr}
    engine_revision = "{engine_revision}",
    flutter_tester = "host-tools/flutter_tester{exe_suffix}",
    font_subset = ":font-subset-tools/font-subset{exe_suffix}",
    frontend_server = "host-tools/frontend_server_aot.dart.snapshot",
    gen_snapshot = select({{
        "@rules_flutter//flutter/private:dbg": "host-tools/gen_snapshot{exe_suffix}",{profile_gen_snapshot_select_arm}
        "//conditions:default": ":gen_snapshot_release",
    }}),
    host_gen_snapshot = "host-tools/gen_snapshot{exe_suffix}",
    icu_data = "host-tools/icudtl.dat",
    impellerc = "host-tools/impellerc{exe_suffix}",
{linux_sysroot_attr}
    material_icons_font = ":material-fonts/MaterialIcons-Regular.otf",
    vm_isolate_snapshot = "host-tools/vm_isolate_snapshot.bin",
    isolate_snapshot = "host-tools/isolate_snapshot.bin",
    shader_lib = ":shader_lib_files",
    patched_sdk = ":patched_sdk",
    platform_kernel_dill = "patched-sdk/flutter_patched_sdk/platform_strong.dill",
    platform_kernel_dill_product = ":patched-sdk-product/flutter_patched_sdk_product/platform_strong.dill",
{version_stamp_attrs}    version = "{flutter_version}",
    visibility = ["//visibility:public"],
)

flutter_product_tools_toolchain(
    name = "product_tools_toolchain",
    platform_kernel_dill_product = select({{
        "@rules_flutter//flutter/private:dbg": None,
        "//conditions:default": ":patched-sdk-product/flutter_patched_sdk_product/platform_strong.dill",
    }}),
    visibility = ["//visibility:public"],
)

flutter_font_subset_toolchain(
    name = "font_subset_toolchain",
{const_finder_attr}    font_subset = ":font-subset-tools/font-subset{exe_suffix}",
    visibility = ["//visibility:public"],
)

flutter_aot_toolchain(
    name = "aot_toolchain",
    gen_snapshot = select({{
        "@rules_flutter//flutter/private:dbg": "host-tools/gen_snapshot{exe_suffix}",{profile_gen_snapshot_select_arm}
        "//conditions:default": ":gen_snapshot_release",
    }}),
    host_gen_snapshot = "host-tools/gen_snapshot{exe_suffix}",
    visibility = ["//visibility:public"],
)

flutter_desktop_engine_toolchain(
    name = "desktop_engine_toolchain",
{desktop_engine_library_attr}
{linux_sysroot_attr}
    visibility = ["//visibility:public"],
)
"""

flutter_engine_artifacts = repository_rule(
    _flutter_engine_artifacts_impl,
    doc = "Downloads core Flutter engine artifacts (Dart SDK, host tools, debug patched SDK) for a given host platform.",
    attrs = {
        "flutter_version": attr.string(
            doc = "The Flutter SDK version (e.g. `3.47.7`). Required unless " +
                  "`local_path` is set; defaults to `\"\"`.",
            default = "",
        ),
        "engine_revision": attr.string(
            doc = "Engine commit hash for downloading artifacts. Required " +
                  "unless `local_path` is set; defaults to `\"\"`.",
            default = "",
        ),
        "dart_sdk_sha256": attr.string(
            doc = "SHA-256 checksum for the host Dart SDK archive. Required " +
                  "unless `local_path` is set; defaults to `\"\"`.",
            default = "",
        ),
        "host_tools_sha256": attr.string(
            doc = "SHA-256 checksum for the host tools archive. Required " +
                  "unless `local_path` is set; defaults to `\"\"`.",
            default = "",
        ),
        "patched_sdk_sha256": attr.string(
            doc = "SHA-256 checksum for `flutter_patched_sdk.zip`. Required " +
                  "unless `local_path` is set; defaults to `\"\"`.",
            default = "",
        ),
        "engine_base_url": attr.string(
            doc = "Optional replacement origin for the engine revision " +
                  "directory used to download the core engine artifacts (an enterprise build). " +
                  "Empty means the default GCS base.",
            default = "",
        ),
        "local_path": attr.string(
            doc = "Optional path to a pre-extracted Flutter SDK " +
                  "(bin/cache layout) to source the core engine artifacts from instead " +
                  "of the network. Mutually exclusive with downloading.",
            default = "",
        ),
        "platform": attr.string(
            doc = "The host platform (e.g. `darwin-arm64`). Must match a key in HOST_PLATFORMS.",
            mandatory = True,
            values = HOST_PLATFORMS.keys(),
        ),
        "sysroot_repo_name": attr.string(
            doc = "Name of the Linux sysroot repo for hermetic GTK3 builds. Required for Linux platforms.",
        ),
        "prebuilt_tools_repo": attr.string(
            doc = "Apparent name of the repository holding a release's prebuilt tools for this version and host (see `//flutter/private:prebuilt_tools.bzl`); empty builds them from source.",
            default = "",
        ),
        "untracked_pack_repo": attr.string(
            doc = "Apparent name of the repository with `package:flutter` compiled in advance without widget creation tracking for this version and host (the `untracked_pack` of `//flutter/private:prebuilt_tools.bzl`); empty compiles it.",
            default = "",
        ),
        "prebuilt_snapshot_tools": attr.string_list(
            doc = "rules_dart's AOT snapshot tools in the `prebuilt_tools_repo` " +
                  "archive (`DART_SNAPSHOT_TOOLS`), passed to the bundled Dart " +
                  "SDK's toolchain as `prebuilt_snapshot_tools`. Empty without an " +
                  "archive or with a rules_dart that has no optional AOT snapshot " +
                  "tools (`OPTIONAL_DART_SNAPSHOT_TOOLS`); then the argument is " +
                  "left out.",
            default = [],
        ),
        "user_repository_name": attr.string(
            default = "flutter",
            doc = "Base name for Flutter repositories (e.g. `flutter`).",
        ),
        "profile_repo_name": attr.string(
            doc = "Name of the repo holding this host's profile gen_snapshot and profile engine.",
        ),
        "flutter_constraints": attr.string_dict(
            doc = "pubspec.lock label → `flutter:` floor constraint, checked " +
                  "against the local SDK's own version at fetch time. Empty " +
                  "means no lock constrains this toolchain. Unused without " +
                  "`local_path`.",
            default = {},
        ),
        "module_compiler_repo": attr.string(
            doc = "Apparent name of the `dart_module_compiler_sources` repository " +
                  "made from the tools pin's `module_compiler` part, by the same " +
                  "extension; empty without one. The bundled Dart SDK's " +
                  "toolchain builds its module compiler from it when rules_dart " +
                  "lists no row for that Dart version.",
            default = "",
        ),
        "module_compiler_dart_version": attr.string(
            doc = "The Dart version of the tools pin's `module_compiler` part; " +
                  "it must be the bundled Dart SDK's.",
            default = "",
        ),
        "module_compiler_revision": attr.string(
            doc = "The Dart commit of the tools pin's `module_compiler` part; " +
                  "it must be the bundled Dart SDK's (its `revision` file).",
            default = "",
        ),
        "tools_pin": attr.string(
            doc = "What names the tools pin in a message (its tag and label).",
            default = "",
        ),
        "_dartdev_patch": attr.label(
            doc = "The dartdev snapshot patcher source, read by label at " +
                  "fetch time. A private dependency of the fetch, not a " +
                  "consumer input.",
            default = "//flutter/private/dartdev_patch:patch.dart",
        ),
        "patch_vm_files": attr.label_keyed_string_dict(
            doc = "`dartvm` label → fetching-host platform for the dartdev " +
                  "patch. The fetch runs the fetching host's own VM on this " +
                  "repo's snapshot; the label's repo is fetched on demand, " +
                  "so non-fetching host repos pay one extra download each. " +
                  "The fetching host itself runs its own repo's `dartvm` " +
                  "and needs no entry.",
            default = {},
        ),
    },
)

def profile_gen_snapshot_path(os_name):
    """Where the profile gen_snapshot sits inside a host profile repo.

    macOS publishes it in a host tools archive; Linux and Windows bundle it
    with the desktop engine, as they do the release one.

    Args:
        os_name: Host OS name (`"macos"`, `"linux"`, or `"windows"`).

    Returns:
        The repo-relative path to `gen_snapshot`.
    """
    if os_name == "macos":
        return "host-tools/gen_snapshot"
    return "engine/gen_snapshot" + (".exe" if os_name == "windows" else "")
