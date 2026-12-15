# public-api: shim

"""Compatibility shim for `//dart/internal:prebuilt_tools.bzl` (removed after one release)."""

load(
    "//dart/internal:prebuilt_tools.bzl",
    _ALL_SNAPSHOT_TOOLS = "ALL_SNAPSHOT_TOOLS",
    _OPTIONAL_SNAPSHOT_TOOLS = "OPTIONAL_SNAPSHOT_TOOLS",
    _PREBUILT_TOOLS = "PREBUILT_TOOLS",
    _PREBUILT_TOOLS_ENV = "PREBUILT_TOOLS_ENV",
    _SNAPSHOT_TOOLS = "SNAPSHOT_TOOLS",
    _prebuilt_dart_tool = "prebuilt_dart_tool",
    _prebuilt_tools_table = "prebuilt_tools_table",
)

visibility("public")

# buildifier: disable=print
print("DEPRECATED: @rules_dart//dart:prebuilt_tools.bzl moved to @rules_dart//dart/internal:prebuilt_tools.bzl; the old path will be removed after one release.")

ALL_SNAPSHOT_TOOLS = _ALL_SNAPSHOT_TOOLS
OPTIONAL_SNAPSHOT_TOOLS = _OPTIONAL_SNAPSHOT_TOOLS
PREBUILT_TOOLS = _PREBUILT_TOOLS
PREBUILT_TOOLS_ENV = _PREBUILT_TOOLS_ENV
SNAPSHOT_TOOLS = _SNAPSHOT_TOOLS
prebuilt_dart_tool = _prebuilt_dart_tool
prebuilt_tools_table = _prebuilt_tools_table
