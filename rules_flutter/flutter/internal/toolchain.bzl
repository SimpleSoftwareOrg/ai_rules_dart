"""Internal toolchain rules re-exported for generated SDK and hub repositories."""

load(
    "//flutter/private:flutter_assets_tool.bzl",
    _flutter_assets_tool = "flutter_assets_tool",
    _flutter_assets_tool_sources = "flutter_assets_tool_sources",
)

visibility("public")

flutter_assets_tool = _flutter_assets_tool
flutter_assets_tool_sources = _flutter_assets_tool_sources
