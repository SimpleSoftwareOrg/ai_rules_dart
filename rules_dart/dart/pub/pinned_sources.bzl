# public-api: shim

"""Compatibility shim for `//dart/pub/internal:pinned_sources.bzl` (removed after one release)."""

load(
    "//dart/pub/internal:pinned_sources.bzl",
    _git_materialize = "git_materialize",
    _git_transport_fetch = "git_transport_fetch",
    _git_version_error = "git_version_error",
    _normalize_git_file_url = "normalize_git_file_url",
    _parse_git_version = "parse_git_version",
    _pinned_source_error = "pinned_source_error",
)

visibility("public")

# buildifier: disable=print
print("DEPRECATED: @rules_dart//dart/pub:pinned_sources.bzl moved to @rules_dart//dart/pub/internal:pinned_sources.bzl; the old path will be removed after one release.")

pinned_source_error = _pinned_source_error
parse_git_version = _parse_git_version
git_version_error = _git_version_error
git_transport_fetch = _git_transport_fetch
git_materialize = _git_materialize
normalize_git_file_url = _normalize_git_file_url
