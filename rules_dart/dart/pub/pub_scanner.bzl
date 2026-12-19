# public-api: shim

"""Compatibility shim for `//dart/pub/internal:pub_scanner.bzl` (removed after one release)."""

load("//dart/pub/internal:pub_scanner.bzl", _pub_scanner_repo = "pub_scanner_repo")

visibility("public")

# buildifier: disable=print
print("DEPRECATED: @rules_dart//dart/pub:pub_scanner.bzl moved to @rules_dart//dart/pub/internal:pub_scanner.bzl; the old path will be removed after one release.")

pub_scanner_repo = _pub_scanner_repo
