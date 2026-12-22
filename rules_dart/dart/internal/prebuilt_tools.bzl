# Internal to rules_flutter. No promise; may change in any release.

"""Internal prebuilt tools helpers for rules_flutter."""

load(
    "//dart/private:prebuilt_tools.bzl",
    _ALL_SNAPSHOT_TOOLS = "ALL_SNAPSHOT_TOOLS",
    _MODULE_COMPILER_ABI = "MODULE_COMPILER_ABI",
    _OPTIONAL_SNAPSHOT_TOOLS = "OPTIONAL_SNAPSHOT_TOOLS",
    _PREBUILT_TOOLS = "PREBUILT_TOOLS",
    _PREBUILT_TOOLS_ENV = "PREBUILT_TOOLS_ENV",
    _PREBUILT_TOOL_ABI = "PREBUILT_TOOL_ABI",
    _SNAPSHOT_TOOLS = "SNAPSHOT_TOOLS",
    _prebuilt_dart_tool = "prebuilt_dart_tool",
    _prebuilt_tools_table = "prebuilt_tools_table",
)

visibility("public")

ALL_SNAPSHOT_TOOLS = _ALL_SNAPSHOT_TOOLS
MODULE_COMPILER_ABI = _MODULE_COMPILER_ABI
OPTIONAL_SNAPSHOT_TOOLS = _OPTIONAL_SNAPSHOT_TOOLS
PREBUILT_TOOLS = _PREBUILT_TOOLS
PREBUILT_TOOLS_ENV = _PREBUILT_TOOLS_ENV
PREBUILT_TOOL_ABI = _PREBUILT_TOOL_ABI
SNAPSHOT_TOOLS = _SNAPSHOT_TOOLS
prebuilt_dart_tool = _prebuilt_dart_tool
prebuilt_tools_table = _prebuilt_tools_table
