"""Helpers for `flutter.linux_pkg_config` and Linux plugin `CMakeLists.txt` resolution."""

load("//flutter/private:cmake_read.bzl", "read_linux_cmake")

BUILTIN_LINUX_PKG_CONFIG = {
    "ayatana-appindicator3-0.1": "@flutter_toolchains//linux_sysroot:ayatana-appindicator3-0.1",
    "epoxy": "@flutter_toolchains//linux_sysroot:epoxy",
    "gtk+-unix-print-3.0": "@flutter_toolchains//linux_sysroot:gtk+-unix-print-3.0",
    "libpulse": "@flutter_toolchains//linux_sysroot:libpulse",
    "libsecret-1": "@flutter_toolchains//linux_sysroot:libsecret-1",
}

_DISALLOWED_MODULE_CHARS = (" ", "\t", "\n", "\r", "=", "<", ">", "!", ";", "(", ")")

def linux_pkg_config_invalid_module_reason(module_name):
    """Validates a pkg-config module name key for `flutter.linux_pkg_config`.

    Args:
        module_name: Candidate pkg-config module name string.

    Returns:
        A human-readable failure reason string if invalid, or `None` when valid.
    """
    if not module_name:
        return "pkg-config module name cannot be empty."
    if module_name.strip() != module_name:
        return 'pkg-config module name "%s" cannot have leading or trailing whitespace.' % module_name
    for ch in _DISALLOWED_MODULE_CHARS:
        if ch in module_name:
            return (
                'pkg-config module name "%s" must be a bare module name without ' +
                "whitespace or version constraints."
            ) % module_name
    return None

def collect_linux_pkg_config(modules):
    """Collects and validates root-module `flutter.linux_pkg_config` tags.

    Args:
        modules: `module_ctx.modules` sequence.

    Returns:
        Dict mapping pkg-config module names to target label strings, starting
        from `BUILTIN_LINUX_PKG_CONFIG` with validated user mappings overlaid.
    """
    merged = dict(BUILTIN_LINUX_PKG_CONFIG)
    user_seen = {}
    for mod in modules:
        tags = getattr(mod.tags, "linux_pkg_config", [])
        if tags and not mod.is_root:
            fail(
                'flutter.linux_pkg_config() is only allowed in the root module (found in module "%s").' % mod.name,
            )
        for tag in tags:
            for pkg_name, target_label in tag.modules.items():
                reason = linux_pkg_config_invalid_module_reason(pkg_name)
                if reason:
                    fail("flutter.linux_pkg_config(modules = ...): " + reason)
                if pkg_name in user_seen:
                    fail(
                        'flutter.linux_pkg_config(modules = ...): duplicate mapping for module "%s".' % pkg_name,
                    )
                label_str = str(target_label)
                user_seen[pkg_name] = label_str
                merged[pkg_name] = label_str
    return merged

def read_linux_pkg_config_modules(ctx):
    """Reads `LINUX_PKG_CONFIG` module names from `@<hub>//:desktop_libraries.bzl`.

    Falls back to `BUILTIN_LINUX_PKG_CONFIG` when `ctx.attr.desktop_libraries`
    is not set (for isolated unit tests).

    Args:
        ctx: Spoke `repository_ctx` (or mock struct with `.attr` and `.read`).

    Returns:
        Dict mapping pkg-config module names to target label strings.
    """
    desktop_libraries = getattr(ctx.attr, "desktop_libraries", None)
    if desktop_libraries == None:
        return dict(BUILTIN_LINUX_PKG_CONFIG)
    content = ctx.read(desktop_libraries)
    marker = "LINUX_PKG_CONFIG = "
    idx = content.find(marker)
    if idx < 0:
        fail("Expected LINUX_PKG_CONFIG in %s" % desktop_libraries)
    json_text = content[idx + len(marker):].strip()
    parsed = json.decode(json_text)
    if type(parsed) != "dict":
        fail("Expected LINUX_PKG_CONFIG dict in %s" % desktop_libraries)
    return parsed

def resolve_linux_cmake_for_spoke(ctx, package_name, linux_src_dir, allow_cmake_only = False):
    """Reads `linux/CMakeLists.txt` in a spoke repo and resolves pkg-config deps and outside sources.

    Args:
        ctx: `repository_ctx` of the spoke repo.
        package_name: Pub package name of the plugin.
        linux_src_dir: Non-empty relative path to Linux plugin sources, or `""`.
        allow_cmake_only: When `True`, still probe `linux/CMakeLists.txt` even
            if `linux_src_dir` is empty (for plugins whose sources live outside
            `linux/`).

    Returns:
        `struct(modules, notes, unsupported, outside_srcs, outside_hdrs,
        outside_hdr_dirs, extra_includes)`.
    """
    empty = struct(
        modules = [],
        notes = [],
        unsupported = [],
        outside_srcs = [],
        outside_hdrs = [],
        outside_hdr_dirs = [],
        extra_includes = [],
    )
    if not linux_src_dir and not allow_cmake_only:
        return empty
    cmake_rel = "linux/CMakeLists.txt"
    if not ctx.path(cmake_rel).exists:
        return empty
    res = read_linux_cmake(package_name, ctx.read(cmake_rel), cmake_path = cmake_rel)
    unsupported = list(res.unsupported)
    notes = list(res.notes)
    if not res.modules and not res.optional_modules:
        return struct(
            modules = [],
            notes = notes,
            unsupported = unsupported,
            outside_srcs = res.outside_srcs,
            outside_hdrs = res.outside_hdrs,
            outside_hdr_dirs = res.outside_hdr_dirs,
            extra_includes = res.extra_includes,
        )

    pkg_map = read_linux_pkg_config_modules(ctx)
    resolved_modules = []
    seen = {}
    for mod in res.modules:
        if mod in pkg_map:
            if mod not in seen:
                seen[mod] = True
                resolved_modules.append(mod)
        else:
            unsupported.append(
                (
                    'Flutter plugin "%s": %s requires pkg-config module "%s", which ' +
                    "is not built-in or mapped in `flutter.linux_pkg_config(" +
                    'modules = {"%s": "//your:target"})`; omit the plugin with ' +
                    '`flutter_linux_app(exclude_plugins = ["%s"])`.'
                ) % (package_name, cmake_rel, mod, mod, package_name),
            )
    for mod in res.optional_modules:
        if mod in pkg_map and mod not in seen:
            seen[mod] = True
            resolved_modules.append(mod)

    return struct(
        modules = resolved_modules,
        notes = notes,
        unsupported = unsupported,
        outside_srcs = res.outside_srcs,
        outside_hdrs = res.outside_hdrs,
        outside_hdr_dirs = res.outside_hdr_dirs,
        extra_includes = res.extra_includes,
    )
