# Internal to rules_flutter. No promise; may change in any release.

"""Internal prebuilt tools helpers for rules_flutter."""

load(
    "//dart/private:prebuilt_tools.bzl",
    _PREBUILT_TOOLS = "PREBUILT_TOOLS",
    _PREBUILT_TOOLS_ENV = "PREBUILT_TOOLS_ENV",
    _SNAPSHOT_TOOLS = "SNAPSHOT_TOOLS",
    _prebuilt_dart_tool = "prebuilt_dart_tool",
    _prebuilt_tools_table = "prebuilt_tools_table",
)

visibility("public")

PREBUILT_TOOLS = _PREBUILT_TOOLS
PREBUILT_TOOLS_ENV = _PREBUILT_TOOLS_ENV
SNAPSHOT_TOOLS = _SNAPSHOT_TOOLS
prebuilt_dart_tool = _prebuilt_dart_tool
prebuilt_tools_table = _prebuilt_tools_table
