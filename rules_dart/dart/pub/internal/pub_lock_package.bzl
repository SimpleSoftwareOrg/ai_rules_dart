# Internal to rules_flutter. No promise; may change in any release.

"""Repository rules that download a single package from a pubspec.lock.

Internal facade: the implementation lives in `//dart/pub/private:pub_lock_package.bzl`."""

load(
    "//dart/pub/private:env_scan.bzl",
    _dep_env_bzl_label = "dep_env_bzl_label",
    _make_spoke_env_keys_bzl = "make_spoke_env_keys_bzl",
    _merge_file_env_keys = "merge_file_env_keys",
    _needs_other_files = "needs_other_files",
    _scan_dart_env_keys = "scan_dart_env_keys",
    _scan_lib_env_files = "scan_lib_env_files",
    _scan_lib_env_keys = "scan_lib_env_keys",
)
load(
    "//dart/pub/private:pub_hooks.bzl",
    _HOOK_TAG_ATTRS = "HOOK_TAG_ATTRS",
    _PUB_HOOK_REPO_ATTRS = "PUB_HOOK_REPO_ATTRS",
    _hook_attrs_block = "hook_attrs_block",
    _hook_repo_attrs = "hook_repo_attrs",
    _hook_settings_of_repo = "hook_settings_of_repo",
    _lock_hook_settings = "lock_hook_settings",
)
load(
    "//dart/pub/private:pub_lock_package.bzl",
    _PUB_LOCK_PACKAGE_ATTRS = "PUB_LOCK_PACKAGE_ATTRS",
    _archive_fetch_error = "archive_fetch_error",
    _derive_language_version = "derive_language_version",
    _fetch_pub_lock_archive = "fetch_pub_lock_archive",
    _make_dart_library_build_content = "make_dart_library_build_content",
    _pub_lock_git_package = "pub_lock_git_package",
    _pub_lock_package = "pub_lock_package",
    _pub_lock_package_sha256_error = "pub_lock_package_sha256_error",
    _run_pub_archive_scan = "run_pub_archive_scan",
    _trim_gzip_trailing_nulls = "trim_gzip_trailing_nulls",
)

visibility("public")

HOOK_TAG_ATTRS = _HOOK_TAG_ATTRS
PUB_HOOK_REPO_ATTRS = _PUB_HOOK_REPO_ATTRS
hook_attrs_block = _hook_attrs_block
hook_repo_attrs = _hook_repo_attrs
hook_settings_of_repo = _hook_settings_of_repo
lock_hook_settings = _lock_hook_settings

derive_language_version = _derive_language_version
make_dart_library_build_content = _make_dart_library_build_content
dep_env_bzl_label = _dep_env_bzl_label
make_spoke_env_keys_bzl = _make_spoke_env_keys_bzl
merge_file_env_keys = _merge_file_env_keys
needs_other_files = _needs_other_files
scan_dart_env_keys = _scan_dart_env_keys
scan_lib_env_files = _scan_lib_env_files
scan_lib_env_keys = _scan_lib_env_keys
run_pub_archive_scan = _run_pub_archive_scan
pub_lock_package_sha256_error = _pub_lock_package_sha256_error
trim_gzip_trailing_nulls = _trim_gzip_trailing_nulls
pub_lock_package = _pub_lock_package

PUB_LOCK_PACKAGE_ATTRS = _PUB_LOCK_PACKAGE_ATTRS
fetch_pub_lock_archive = _fetch_pub_lock_archive

archive_fetch_error = _archive_fetch_error
pub_lock_git_package = _pub_lock_git_package
