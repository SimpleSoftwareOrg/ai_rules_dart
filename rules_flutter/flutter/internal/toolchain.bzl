"""Internal toolchain rules re-exported for generated SDK and hub repositories."""

load(
    "//flutter/private:flutter_assets_tool.bzl",
    _flutter_assets_tool = "flutter_assets_tool",
    _flutter_assets_tool_sources = "flutter_assets_tool_sources",
)
load(
    "//flutter/private:xtool_darwin_sdk_repo.bzl",
    _xtool_darwin_cc_toolchain_config = "xtool_darwin_cc_toolchain_config",
    _xtool_darwin_sdk_status = "xtool_darwin_sdk_status",
    _xtool_darwin_sdk_target = "xtool_darwin_sdk_target",
)

visibility("public")

flutter_assets_tool = _flutter_assets_tool
flutter_assets_tool_sources = _flutter_assets_tool_sources
xtool_darwin_cc_toolchain_config = _xtool_darwin_cc_toolchain_config
xtool_darwin_sdk_status = _xtool_darwin_sdk_status
xtool_darwin_sdk_target = _xtool_darwin_sdk_target
