# public-api: shim

"""Compatibility shim for `//dart/pub/internal:pub_lock_scc.bzl` (removed after one release)."""

load(
    "//dart/pub/internal:pub_lock_scc.bzl",
    _make_dart_package_member_build_content = "make_dart_package_member_build_content",
    _make_scc_merged_build_content = "make_scc_merged_build_content",
    _pub_lock_scc_package = "pub_lock_scc_package",
    _scc_member_hook_error = "scc_member_hook_error",
)

visibility("public")

# buildifier: disable=print
print("DEPRECATED: @rules_dart//dart/pub:pub_lock_scc.bzl moved to @rules_dart//dart/pub/internal:pub_lock_scc.bzl; the old path will be removed after one release.")

make_dart_package_member_build_content = _make_dart_package_member_build_content
scc_member_hook_error = _scc_member_hook_error
make_scc_merged_build_content = _make_scc_merged_build_content
pub_lock_scc_package = _pub_lock_scc_package
