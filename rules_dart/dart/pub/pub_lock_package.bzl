# public-api: shim

"""Compatibility shim for `//dart/pub/internal:pub_lock_package.bzl` (removed after one release)."""

load(
    "//dart/pub/internal:pub_lock_package.bzl",
    _HOOK_TAG_ATTRS = "HOOK_TAG_ATTRS",
    _PUB_HOOK_REPO_ATTRS = "PUB_HOOK_REPO_ATTRS",
    _PUB_LOCK_PACKAGE_ATTRS = "PUB_LOCK_PACKAGE_ATTRS",
    _archive_fetch_error = "archive_fetch_error",
    _derive_language_version = "derive_language_version",
    _fetch_pub_lock_archive = "fetch_pub_lock_archive",
    _hook_attrs_block = "hook_attrs_block",
    _hook_repo_attrs = "hook_repo_attrs",
    _hook_settings_of_repo = "hook_settings_of_repo",
    _lock_hook_settings = "lock_hook_settings",
    _make_dart_library_build_content = "make_dart_library_build_content",
    _pub_lock_git_package = "pub_lock_git_package",
    _pub_lock_package = "pub_lock_package",
    _pub_lock_package_sha256_error = "pub_lock_package_sha256_error",
    _run_pub_archive_scan = "run_pub_archive_scan",
    _trim_gzip_trailing_nulls = "trim_gzip_trailing_nulls",
)

visibility("public")

# buildifier: disable=print
print("DEPRECATED: @rules_dart//dart/pub:pub_lock_package.bzl moved to @rules_dart//dart/pub/internal:pub_lock_package.bzl; the old path will be removed after one release.")

HOOK_TAG_ATTRS = _HOOK_TAG_ATTRS
PUB_HOOK_REPO_ATTRS = _PUB_HOOK_REPO_ATTRS
hook_attrs_block = _hook_attrs_block
hook_repo_attrs = _hook_repo_attrs
hook_settings_of_repo = _hook_settings_of_repo
lock_hook_settings = _lock_hook_settings

derive_language_version = _derive_language_version
make_dart_library_build_content = _make_dart_library_build_content
run_pub_archive_scan = _run_pub_archive_scan
pub_lock_package_sha256_error = _pub_lock_package_sha256_error
trim_gzip_trailing_nulls = _trim_gzip_trailing_nulls
pub_lock_package = _pub_lock_package

PUB_LOCK_PACKAGE_ATTRS = _PUB_LOCK_PACKAGE_ATTRS
fetch_pub_lock_archive = _fetch_pub_lock_archive

archive_fetch_error = _archive_fetch_error
pub_lock_git_package = _pub_lock_git_package
