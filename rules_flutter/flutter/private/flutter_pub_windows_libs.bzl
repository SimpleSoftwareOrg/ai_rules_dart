"""Validation, normalization, and CMake resolution for Windows plugin link libraries."""

load(":cmake_read.bzl", "read_windows_cmake")

visibility(["//flutter/..."])

def _invalid_lib_reason(lib):
    """Returns a non-empty reason if `lib` is not a valid Windows system library name."""
    if not lib:
        return "empty library name"
    for ch in (" ", "\t", "\n", "\r", "/", "\\", "$", ";", '"', "'"):
        if ch in lib:
            return "contains invalid character %r" % ch
    if "::" in lib:
        return "looks like a CMake imported target ('::')"
    if lib.startswith("-"):
        return "starts with '-'; pass a library name instead of a flag"
    stem = lib[:-4] if len(lib) > 4 and lib.lower().endswith(".lib") else lib
    if not stem:
        return "missing library name before '.lib'"
    return ""

def normalize_windows_link_libs(libs):
    """Normalizes CMake library names or `.lib` names into deduplicated `*.lib` linkopts.

    Args:
        libs: Iterable of library names (`"shlwapi"` or `"shlwapi.lib"`).

    Returns:
        List of deduplicated `"<name>.lib"` strings in first-seen order.
    """
    out = []
    seen = {}
    for lib in libs:
        stem = lib[:-4] if len(lib) > 4 and lib.lower().endswith(".lib") else lib
        if not stem:
            continue
        key = stem.lower()
        if key not in seen:
            seen[key] = True
            out.append(stem + ".lib")
    return out

def windows_link_libs_lock_error(plugin_link_libs, lock_packages, sdk_packages = ()):
    """Refuses `flutter.pub(windows_plugin_link_libs = ...)` keys/values that are invalid.

    Args:
        plugin_link_libs: Dict of plugin package name -> list of library names.
        lock_packages: Locked package names in the hub.
        sdk_packages: Flutter SDK package names in the lock.

    Returns:
        First error message in sorted-key order, or `""` when valid.
    """
    available = {name: True for name in lock_packages}
    sdk = {name: True for name in sdk_packages}
    for plugin in sorted(plugin_link_libs.keys()):
        if plugin not in available:
            return (
                'flutter.pub(windows_plugin_link_libs = ...): key "{plugin}" ' +
                "is not a package in the lock. Name a locked package, or " +
                "remove the entry."
            ).format(plugin = plugin)
        if plugin in sdk:
            return (
                'flutter.pub(windows_plugin_link_libs = ...): key "{plugin}" ' +
                "is a Flutter SDK package; Flutter SDK packages are not " +
                "configurable through windows_plugin_link_libs. Remove the entry."
            ).format(plugin = plugin)
        for lib in plugin_link_libs[plugin]:
            reason = _invalid_lib_reason(lib)
            if reason:
                return (
                    'flutter.pub(windows_plugin_link_libs = ...): "%s" ' +
                    "has invalid library entry %r (%s)."
                ) % (plugin, lib, reason)
    return ""

def windows_link_libs_overlay_error(plugin, has_link_libs, uses_overlay):
    """Refuses `windows_plugin_link_libs` when a BUILD overlay covers the plugin."""
    if not has_link_libs or not uses_overlay:
        return ""
    return (
        'flutter.pub(windows_plugin_link_libs = ...): "{plugin}" uses a BUILD ' +
        "overlay, so windows_plugin_link_libs reaches nothing. Remove the " +
        "entry or set `linkopts` directly in the overlay."
    ).format(plugin = plugin)

def windows_link_libs_sources_error(plugin, has_link_libs, windows_src_dir):
    """Refuses `windows_plugin_link_libs` when the plugin has no Windows sources."""
    if not has_link_libs or windows_src_dir:
        return ""
    return (
        'flutter.pub(windows_plugin_link_libs = ...): "{plugin}" has no ' +
        "Windows sources, so its link libraries reach nothing. Remove the entry."
    ).format(plugin = plugin)

def check_windows_link_libs(package_name, has_link_libs, windows_src_dir, uses_overlay):
    """Validates `windows_plugin_link_libs` usage inside a spoke/member generator.

    Args:
      package_name: Pub package name of the plugin.
      has_link_libs: Whether `windows_plugin_link_libs` sets an entry for this package.
      windows_src_dir: Detected Windows source directory, or `""` if none.
      uses_overlay: Whether a BUILD overlay replaces generated targets.
    """
    err = windows_link_libs_overlay_error(package_name, has_link_libs, uses_overlay)
    if not err:
        err = windows_link_libs_sources_error(package_name, has_link_libs, windows_src_dir)
    if err:
        fail(err)

def resolve_windows_cmake_for_spoke(
        ctx,
        package_name,
        windows_src_dir,
        has_override = None,
        override_libs = None,
        allow_cmake_only = False):
    """Resolves `linkopts`, `unsupported`, and outside CMake sources for a Windows plugin.

    When `windows_plugin_link_libs` explicitly overrides `package_name`, the
    normalized override libraries are returned and `CMakeLists.txt` unsupported
    diagnostics are cleared, while any outside-directory sources and include dirs
    discovered in `windows/CMakeLists.txt` are still preserved.

    Args:
      ctx: Repository (or member facade) context.
      package_name: Pub package name of the plugin.
      windows_src_dir: Detected Windows source directory, or `""`.
      has_override: Optional bool overriding `ctx.attr.has_windows_link_libs`.
      override_libs: Optional list overriding `ctx.attr.windows_link_libs`.
      allow_cmake_only: When `True`, still probe `windows/CMakeLists.txt` even
          if `windows_src_dir` is empty.

    Returns:
      `struct(linkopts, unsupported, outside_srcs, outside_hdrs,
      outside_hdr_dirs, extra_includes)`.
    """
    empty = struct(
        linkopts = [],
        unsupported = [],
        outside_srcs = [],
        outside_hdrs = [],
        outside_hdr_dirs = [],
        extra_includes = [],
    )
    if not windows_src_dir and not allow_cmake_only:
        return empty

    cmake_base = windows_src_dir.rstrip("/") if windows_src_dir else "windows"
    cmake_path = cmake_base + "/CMakeLists.txt"
    cmake_res = (
        read_windows_cmake(package_name, ctx.read(cmake_path), cmake_path) if ctx.path(cmake_path).exists else None
    )

    has_link_libs = (
        has_override if has_override != None else getattr(ctx.attr, "has_windows_link_libs", False)
    )
    if has_link_libs:
        libs = override_libs if override_libs != None else getattr(ctx.attr, "windows_link_libs", [])
        return struct(
            linkopts = normalize_windows_link_libs(libs),
            unsupported = [],
            outside_srcs = cmake_res.outside_srcs if cmake_res else [],
            outside_hdrs = cmake_res.outside_hdrs if cmake_res else [],
            outside_hdr_dirs = cmake_res.outside_hdr_dirs if cmake_res else [],
            extra_includes = cmake_res.extra_includes if cmake_res else [],
        )

    if cmake_res == None:
        return empty

    return struct(
        linkopts = normalize_windows_link_libs(cmake_res.libs),
        unsupported = cmake_res.unsupported,
        outside_srcs = cmake_res.outside_srcs,
        outside_hdrs = cmake_res.outside_hdrs,
        outside_hdr_dirs = cmake_res.outside_hdr_dirs,
        extra_includes = cmake_res.extra_includes,
    )
