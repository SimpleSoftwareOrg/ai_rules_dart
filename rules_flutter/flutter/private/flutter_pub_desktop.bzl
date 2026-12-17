"""Desktop (Linux/Windows) source detection for Flutter plugins.

Shared between `flutter_pub_package.bzl` (hub spokes) and
`flutter_project_plugins.bzl` (in-repo plugins for Gazelle).
"""

load(":flutter_pub_apple.bzl", _has_files_under = "has_files_under")

visibility(["//flutter/..."])

_DESKTOP_SRC_EXTENSIONS = ("cc", "cpp", "c", "h", "hh", "hpp")

def _detect_desktop_source_dir(ctx, package_name, platform):
    """Return `platform` if `<package>/<platform>` contains C/C++ files."""
    if _has_files_under(ctx, platform, _DESKTOP_SRC_EXTENSIONS, package_name):
        return platform
    return ""

def detect_desktop_plugin_sources(ctx, package_name, plugin_block):
    """Detect Linux/Windows source directories when `pluginClass` is set.

    Args:
        ctx: Context providing `.path(rel_path)`.
        package_name: Dart package name, for error messages.
        plugin_block: Struct from `parse_flutter_plugin_block`.

    Returns:
        `struct(linux, windows)` with `"linux"` / `"windows"` or `""`.
    """
    linux_info = plugin_block.platforms.get("linux", {})
    windows_info = plugin_block.platforms.get("windows", {})
    linux_src_dir = ""
    windows_src_dir = ""
    if linux_info and linux_info.get("pluginClass", ""):
        linux_src_dir = _detect_desktop_source_dir(ctx, package_name, "linux")
    if windows_info and windows_info.get("pluginClass", ""):
        windows_src_dir = _detect_desktop_source_dir(ctx, package_name, "windows")
    return struct(linux = linux_src_dir, windows = windows_src_dir)
