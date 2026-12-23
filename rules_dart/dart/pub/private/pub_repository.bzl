"""Repository rule for downloading a single pub.dev package."""

load("//dart/pub/private:build_content.bzl", "PACKAGE_FILES_ATTR_DOC", "make_dart_library_build_content")
load("//dart/pub/private:env_scan.bzl", "dep_env_bzl_labels", "make_spoke_env_keys_bzl", "scan_lib_env_keys")
load("//dart/pub/private:language_version.bzl", "derive_language_version")
load("//dart/pub/private:pinned_sources.bzl", "pinned_source_error")
load("//dart/pub/private:pub_hooks.bzl", "hook_attrs_block")
load("//dart/pub/private:pub_lock_package.bzl", "fetch_hosted_pub_archive")
load("//dart/pub/private:pubspec_data.bzl", "pubspec_environment_error", "pubspec_sdk_constraint")
load("//dart/pub/private:yaml2json.bzl", "yaml_to_json")

visibility(["//dart/..."])

def pub_package_sha256_error(package_name, version, sha256):
    """Validates `sha256` for a `pub_package` target.

    Args:
        package_name: The pub.dev package name.
        version: The package version string.
        sha256: Candidate SHA-256 checksum string.

    Returns:
        An error string when `sha256` is empty or not 64 lowercase hex digits,
        or None when valid.
    """
    return pinned_source_error(
        "hosted",
        package_name,
        version,
        sha256 = sha256,
        rule = "pub_package",
    )

def _pub_package_impl(ctx):
    err = pub_package_sha256_error(
        ctx.attr.package_name,
        ctx.attr.version,
        ctx.attr.sha256,
    )
    if err:
        fail(err)

    url = "https://pub.dev/api/archives/{name}-{version}.tar.gz".format(
        name = ctx.attr.package_name,
        version = ctx.attr.version,
    )

    # The same checked fetch as a locked package's: the download against the
    # sha256, the gzip padding trimmed (pub.dev pads some archives, such as
    # `nested` 1.0.0, with NUL bytes past the gzip trailer), the archive
    # headers refused before the extractor trusts them, and the extracted
    # symlinks checked.
    fetch_hosted_pub_archive(
        ctx,
        name = ctx.attr.package_name,
        url = url,
        sha256 = ctx.attr.sha256,
        fetch_error = (
            "pub.package(name = \"%s\", version = \"%s\"): could not download %s " +
            "(Bazel's WARNING above says why). Check the version and its sha256."
        ) % (ctx.attr.package_name, ctx.attr.version, url),
    )

    # Read the package's pubspec.yaml so we can mirror pub's per-package
    # languageVersion behaviour. This lets the analyzer apply the right
    # language semantics for packages whose SDK floor predates the running
    # Dart SDK (e.g. `state_notifier` with `sdk: ">=2.12.0"`).
    pubspec_label = ctx.attr.package_name + "/pubspec.yaml"
    pubspec = yaml_to_json(ctx, ["pubspec.yaml"], [pubspec_label])[0]
    sdk_err = pubspec_environment_error(pubspec, pubspec_label)
    if sdk_err:
        fail(sdk_err)
    sdk_constraint = pubspec_sdk_constraint(pubspec)
    language_version = derive_language_version(sdk_constraint)

    dep_labels = ["@{dep}".format(dep = dep) for dep in ctx.attr.deps]
    own_env_keys = scan_lib_env_keys(ctx)
    ctx.file("env_keys.bzl", make_spoke_env_keys_bzl(
        own_env_keys,
        dep_env_bzl_labels(dep_labels),
    ))

    # Generate BUILD.bazel with a dart_library target. `deps` here names sibling
    # repositories, whose default target carries the repo's own name.
    build_content = make_dart_library_build_content(
        name = ctx.attr.package_name,
        deps = dep_labels,
        language_version = language_version,
        version = ctx.attr.version,
        package_files = ctx.attr.package_files,
        # Its hooks run as a locked package's do, with no user defines: a
        # `pub.package()` has no workspace pubspec.
        hooks = hook_attrs_block(
            build_hook = ctx.path("hook/build.dart").exists,
            link_hook = ctx.path("hook/link.dart").exists,
            settings = None,
        ),
        env_keys = True,
        suite_host = True,
    )

    ctx.file("BUILD.bazel", build_content)
    return ctx.repo_metadata(reproducible = True)

pub_package = repository_rule(
    implementation = _pub_package_impl,
    attrs = {
        "package_name": attr.string(
            doc = "The pub.dev package name.",
            mandatory = True,
        ),
        "version": attr.string(
            doc = "The package version to download.",
            mandatory = True,
        ),
        "sha256": attr.string(
            doc = "SHA256 hash of the package archive for integrity verification.",
            mandatory = True,
        ),
        "deps": attr.string_list(
            doc = "Repository names of pub packages this package depends on.",
            default = [],
        ),
        "package_files": attr.string_list(
            doc = "Applies to the pub.dev package this repository downloads. " + PACKAGE_FILES_ATTR_DOC,
            default = ["pubspec.yaml", "LICENSE*"],
        ),
    },
    doc = "Downloads a pub.dev package and generates a dart_library BUILD target.",
)
