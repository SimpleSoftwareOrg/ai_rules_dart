# public-api: shim

"""Compatibility shim for `//dart/pub/internal:pub_lock_hub.bzl` (removed after one release)."""

load(
    "//dart/pub/internal:pub_lock_hub.bzl",
    _pub_lock_hub = "pub_lock_hub",
    _pub_lock_hub_content = "pub_lock_hub_content",
)

visibility("public")

# buildifier: disable=print
print("DEPRECATED: @rules_dart//dart/pub:pub_lock_hub.bzl moved to @rules_dart//dart/pub/internal:pub_lock_hub.bzl; the old path will be removed after one release.")

pub_lock_hub_content = _pub_lock_hub_content
pub_lock_hub = _pub_lock_hub
