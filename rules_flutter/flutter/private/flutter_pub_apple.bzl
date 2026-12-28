"""Apple plugin spoke parts of the `flutter pub get` analog.

Hosts the Apple half of `flutter_pub_package.bzl`'s spoke generator: source
and privacy-manifest detection for the SwiftPM (`ios/<pkg>/`,
`macos/<pkg>/`, `darwin/<pkg>`) and legacy (`<platform>/Classes`,
`darwin/Classes`) layouts, the `flutter_apple_plugin_library` pair renderer,
the `apple_libs` / `apple_privacy_files` selects and the
extra-loads/extra-targets joiners for the `flutter_plugin` template, and the
SwiftPM product links a plugin's `Package.swift` declares. Split out of
`flutter_pub_package.bzl` so that file stays under the god-file limit;
`flutter_pub_package.bzl` loads the pieces its pipeline still needs.
"""

load(
    ":flutter_pub_apple_byname.bzl",
    "apple_swiftpm_declares_package",
    "apple_swiftpm_names_product",
    "apple_swiftpm_resolve_byname",
)
load(
    ":flutter_pub_apple_deps.bzl",
    _apple_swiftpm_synthetic_manifest = "apple_swiftpm_synthetic_manifest",
    _select_apple_swiftpm_deps = "select_apple_swiftpm_deps",
)
load(":flutter_pub_hub_read.bzl", "hub_package_finder")
load(":flutter_pub_plugin_deps.bzl", "mapped_apple_plugin_deps")
load(":flutter_pub_walk.bzl", "PUB_WALK_BOUND", "has_files_under_walk")
load(":podspec_read.bzl", "detect_apple_podspecs")
load(":starlark_literal.bzl", "starlark_string_literal")
load(":swiftpm_manifest.bzl", "parse_swiftpm_plugin_package", "swiftpm_env_set_error")
load(":swiftpm_paths.bzl", "swiftpm_normalize_relative_path")
load(":swiftpm_resolved.bzl", "read_ios_native_deps", "read_swiftpm_checksums", "read_swiftpm_pins", "swiftpm_unpinned_errors")
load(":swiftpm_translate.bzl", "swiftpm_is_model_label", "swiftpm_locate_package_dep")

visibility(["//flutter/..."])

# Apple source extensions we sweep into the per-platform plugin library.
_APPLE_SRC_EXTENSIONS = ("swift", "m", "mm", "h")

def _ctx_has_files_readdir(ctx, relative_path):
    """A `has_files_under_walk` reader over one spoke directory via `ctx.path`.

    Args:
        ctx: The spoke's repository context.
        relative_path: The package-relative directory the walk is rooted at.

    Returns:
        A `readdir` callable as `has_files_under_walk` takes it: a missing
        directory reads as empty, matching the walk's old skip.
    """

    def readdir(rel_dir):
        """The immediate children of `relative_path/rel_dir`."""
        full = relative_path if rel_dir == "" else relative_path + "/" + rel_dir
        node = ctx.path(full)
        if not node.exists:
            return []
        return [struct(name = child.basename, is_dir = child.is_dir) for child in node.readdir()]

    return readdir

def has_files_under(ctx, relative_path, extensions = None, package_name = "", bound = PUB_WALK_BOUND):
    """Check `<package>/<relative_path>` for source files.

    Returns True if the directory exists and contains at least one file
    matching one of `extensions` (any file when `extensions` is None).
    `ctx.path(p).readdir()` is the documented repo-rule way to walk a
    directory; recursing in Starlark keeps the logic local instead of
    forking out to `find`. The walk shares the pub spoke bound
    (`PUB_WALK_BOUND`): reaching it with directories unvisited fails the
    fetch naming the package, the directory, and the bound, instead of
    silently reporting no sources from a half-walked tree.

    Args:
        ctx: The spoke's repository context.
        relative_path: The package-relative directory to sweep.
        extensions: File extensions to match, or None for any file.
        package_name: The pub package name, for walk error messages.
        bound: The maximum directories the shared walk visits.

    Returns:
        True when the directory holds at least one matching file.
    """
    root = ctx.path(relative_path)
    if not root.exists:
        return False
    found = has_files_under_walk(
        _ctx_has_files_readdir(ctx, relative_path),
        "",
        package_name,
        extensions,
        bound,
    )
    if found.error:
        fail(found.error)
    return found.found

def _detect_apple_source_dirs(ctx, package_name, platform, shared_darwin_source):
    """List Apple source directory globs for the given platform.

    Returns the relative-to-package-root directories that contain Apple
    sources for `platform`. Empty list when no sources are detected.
    """
    candidates = []

    # Modern SwiftPM layout: <platform>/<pkg>/Sources/<pkg>/...
    swiftpm_dir = "{plat}/{pkg}/Sources/{pkg}".format(plat = platform, pkg = package_name)
    if has_files_under(ctx, swiftpm_dir, _APPLE_SRC_EXTENSIONS, package_name):
        candidates.append(swiftpm_dir)

    # Shared darwin source layout: darwin/Classes/...
    if shared_darwin_source:
        darwin_dir = "darwin/Classes"
        if has_files_under(ctx, darwin_dir, _APPLE_SRC_EXTENSIONS, package_name):
            candidates.append(darwin_dir)

        # Legacy darwin SwiftPM (older path_provider_foundation versions).
        darwin_swiftpm_dir = "darwin/{pkg}/Sources/{pkg}".format(pkg = package_name)
        if has_files_under(ctx, darwin_swiftpm_dir, _APPLE_SRC_EXTENSIONS, package_name):
            candidates.append(darwin_swiftpm_dir)

    # Legacy split layout: <platform>/Classes/...
    legacy_dir = "{plat}/Classes".format(plat = platform)
    if has_files_under(ctx, legacy_dir, _APPLE_SRC_EXTENSIONS, package_name):
        candidates.append(legacy_dir)

    return candidates

def _detect_apple_include_dirs(ctx, source_dirs, package_name):
    """Collect SwiftPM-canonical public-header directories for the given Apple sources.

    SwiftPM's `publicHeadersPath: "include"` (the default) places public
    headers at `Sources/<Target>/include/[<Module>/]Foo.h` and adds the
    `include` directory to the lib's own header search path. Plugins
    relying on this convention `#import "Foo.h"` (bare basename) from
    sibling `.m` files; without an explicit `-I` flag clang can't find
    the header. Mirror SwiftPM by adding both `include` and the
    `include/<pkg>` nested subdirectory (when present) — covers
    headers placed directly under `include/` and the more common
    umbrella-style layout.
    """
    include_dirs = []
    for src_dir in source_dirs:
        include_root = src_dir + "/include"
        include_root_path = ctx.path(include_root)
        if include_root_path.exists:
            include_dirs.append(include_root)
            nested = include_root + "/" + package_name
            if ctx.path(nested).exists:
                include_dirs.append(nested)
    return include_dirs

def glob_block(srcs_dirs, extensions):
    """Format a `glob([...])` expression covering the given extensions.

    Each directory in `srcs_dirs` is recursively swept for files matching
    any extension in `extensions`. `test/` and `example/` subtrees are
    excluded — pub plugins routinely ship integration tests next to
    their plugin source, but those should never be linked into the
    runner.

    Args:
        srcs_dirs: Package-relative source directories to sweep.
        extensions: File extensions to include in the glob.

    Returns:
        A `glob(...)` expression string with test/example excludes.
    """
    patterns = []
    excludes = []
    for d in srcs_dirs:
        for ext in extensions:
            patterns.append("{}/**/*.{}".format(d, ext))
        excludes.append("{}/test/**".format(d))
        excludes.append("{}/example/**".format(d))

    # Directories embed the pub package name, which lock classification
    # already refused when quotable; every pattern still renders through the
    # escaping helper, so an odd name lands inert inside a string literal.
    quoted = ["        " + starlark_string_literal(p) + "," for p in patterns]
    excl_quoted = ["        " + starlark_string_literal(e) + "," for e in excludes]
    return "glob(\n        [\n{}\n        ],\n        exclude = [\n{}\n        ],\n        allow_empty = True,\n    )".format("\n".join(quoted), "\n".join(excl_quoted))

def apple_plugin_targets(name, srcs_dirs, include_dirs, platform, plugin_defines = []):
    """The `flutter_apple_plugin_library` of one platform.

    Args:
        name: The pub package name used for the target names.
        srcs_dirs: Package-relative source directories.
        include_dirs: Header search paths for the library.
        platform: `"ios"` or `"macos"`.
        plugin_defines: Preprocessor defines for the generated library, in
            the order given. Empty emits no attribute, so the text matches
            the pre-`ios_plugin_defines` output byte for byte.

    Returns:
        The rendered library target.
    """

    # `name` is a lock package name (refused quotable at classification) and
    # `platform` is a fixed literal at every call site; `srcs` globs, the
    # `includes` list and the defines render through the escaping helper.
    defines_block = ""
    if plugin_defines:
        defines_block = "    plugin_defines = {},\n".format(starlark_string_literal(plugin_defines))
    return """
flutter_apple_plugin_library(
    name = "{name}_apple_{platform}",
    srcs = {srcs},
    includes = {includes},
{defines}    module_name = "{name}",
    platform = "{platform}",
    visibility = ["//visibility:public"],
)""".format(
        name = name,
        platform = platform,
        srcs = glob_block(srcs_dirs, _APPLE_SRC_EXTENSIONS),
        includes = starlark_string_literal(include_dirs),
        defines = defines_block,
    )

# In an iOS app that takes its CocoaPods plugins from a pinned model
# (`flutter_ios_app(apple_model = ...)`), the model's pods are a plugin's
# native side and its privacy manifest lies in the pod's resource bundle: the
# package then contributes neither. The setting is on only inside such an
# app's own configuration, and refines the plain iOS branch beside it.
_MODEL_BRANCH = """        "@rules_flutter//flutter/private/settings:plugins_from_model_on": [],
"""
_MODEL_DICT_BRANCH = """        "@rules_flutter//flutter/private/settings:plugins_from_model_on": {},
"""

# Refines the macOS branch beside it: without Xcode nothing builds the library, and its analysis fails.
_NO_XCODE_BRANCH = """        "@rules_flutter//flutter/private/settings:macos_without_xcode": [],
"""

def plugin_apple_libs_arg(name, apple_macos_srcs_dirs, apple_ios_srcs_dirs):
    """The `apple_libs` select routing each OS to its library.

    Args:
        name: The pub package name used for the library target names.
        apple_macos_srcs_dirs: Detected macOS source directories.
        apple_ios_srcs_dirs: Detected iOS source directories.

    Returns:
        The rendered `apple_libs` select, or empty when no Apple sources.
    """
    if not (apple_macos_srcs_dirs or apple_ios_srcs_dirs):
        return ""

    # Branch labels compose the classified package name with fixed
    # suffixes; nothing walked or declared reaches them unquoted.
    macos_branch = '            ":{name}_apple_macos",'.format(name = name) if apple_macos_srcs_dirs else ""
    ios_branch = '            ":{name}_apple_ios",'.format(name = name) if apple_ios_srcs_dirs else ""
    return """    apple_libs = select({{
        "@platforms//os:macos": [
{macos_branch}
        ],
{no_xcode_branch}        "@platforms//os:ios": [
{ios_branch}
        ],
{model_branch}        "//conditions:default": [],
    }}),
""".format(
        macos_branch = macos_branch,
        no_xcode_branch = _NO_XCODE_BRANCH if macos_branch else "",
        ios_branch = ios_branch,
        model_branch = _MODEL_BRANCH,
    )

def has_desktop_plugin_target(
        src_dir,
        extra_srcs = [],
        extra_hdrs = [],
        extra_includes = [],
        unsupported = []):
    """Whether a desktop plugin needs a `flutter_<platform>_plugin_library` target."""
    return bool(src_dir or extra_srcs or extra_hdrs or extra_includes or unsupported)

def plugin_desktop_libs_arg(name, src_dir, platform, active = False):
    """The `<platform>_libs` select gating a desktop library behind its OS and model setting.

    Returns empty when `plugins_from_model` is on (including exec configuration
    for `flutter_pub_packages`) so non-desktop apps do not trigger desktop checks.
    """
    if not (src_dir or active):
        return ""
    return """    {platform}_libs = select({{
        "@platforms//os:{platform}": [
            ":{name}_{platform}",
        ],
{model_branch}        "//conditions:default": [],
    }}),
""".format(
        name = name,
        platform = platform,
        model_branch = _MODEL_BRANCH,
    )

def _privacy_bundle_dict_lines(bundle_map, manifests):
    """Formats sorted `manifest: bundle_name` lines for one platform branch."""
    manifest_set = {m: True for m in manifests} if manifests != None else None
    lines = []
    for path in sorted(bundle_map.keys()):
        if manifest_set != None and path not in manifest_set:
            continue
        lines.append(
            "            " + starlark_string_literal(path) + ": " +
            starlark_string_literal(bundle_map[path]) + ",",
        )
    return "\n".join(lines)

def _privacy_bundles_select_arg(
        apple_macos_privacy_bundles,
        apple_ios_privacy_bundles,
        macos_manifests,
        ios_manifests):
    """Renders `apple_privacy_bundles = select(...)`, or empty when all entries default."""
    macos_lines = _privacy_bundle_dict_lines(apple_macos_privacy_bundles or {}, macos_manifests)
    ios_lines = _privacy_bundle_dict_lines(apple_ios_privacy_bundles or {}, ios_manifests)
    if not (macos_lines or ios_lines):
        return ""
    macos_block = "{\n%s\n        }" % macos_lines if macos_lines else "{}"
    ios_block = "{\n%s\n        }" % ios_lines if ios_lines else "{}"
    return """    apple_privacy_bundles = select({{
        "@platforms//os:macos": {macos_block},
        "@platforms//os:ios": {ios_block},
{model_branch}        "//conditions:default": {{}},
    }}),
""".format(
        macos_block = macos_block,
        ios_block = ios_block,
        model_branch = _MODEL_DICT_BRANCH,
    )

def plugin_privacy_files_arg(
        apple_macos_privacy_manifests,
        apple_ios_privacy_manifests,
        apple_macos_privacy_bundles = {},
        apple_ios_privacy_bundles = {}):
    """The `apple_privacy_files` (and optional `apple_privacy_bundles`) selects.

    Split per-platform via select() so the macOS bundle never picks up
    iOS-only manifests (and vice versa) — different platforms can declare
    different privacy uses, and Apple's submission validator aggregates
    whatever it finds in the per-platform bundle.

    Args:
        apple_macos_privacy_manifests: macOS privacy manifest paths.
        apple_ios_privacy_manifests: iOS privacy manifest paths.
        apple_macos_privacy_bundles: Optional `{path: bundle_name}` from macOS podspec `resource_bundles`.
        apple_ios_privacy_bundles: Optional `{path: bundle_name}` from iOS podspec `resource_bundles`.

    Returns:
        The rendered `apple_privacy_files` (plus `apple_privacy_bundles` when
        non-empty) select, or empty when none.
    """
    if not (apple_macos_privacy_manifests or apple_ios_privacy_manifests):
        return ""

    # Manifest paths are walked from detected source directories plus a
    # fixed file name; each renders through the escaping helper.
    macos_lines = "\n".join(["            " + starlark_string_literal(p) + "," for p in apple_macos_privacy_manifests])
    ios_lines = "\n".join(["            " + starlark_string_literal(p) + "," for p in apple_ios_privacy_manifests])
    files_arg = """    apple_privacy_files = select({{
        "@platforms//os:macos": [
{macos_lines}
        ],
        "@platforms//os:ios": [
{ios_lines}
        ],
{model_branch}        "//conditions:default": [],
    }}),
""".format(
        macos_lines = macos_lines,
        ios_lines = ios_lines,
        model_branch = _MODEL_BRANCH,
    )
    bundles_arg = _privacy_bundles_select_arg(
        apple_macos_privacy_bundles,
        apple_ios_privacy_bundles,
        apple_macos_privacy_manifests,
        apple_ios_privacy_manifests,
    )
    return files_arg + bundles_arg

def detect_apple_plugin_sources(ctx, package_name, plugin_block):
    """Detects Apple sources per platform when pluginClass is set.

    Args:
        ctx: The spoke's repository context.
        package_name: The pub package name to sweep.
        plugin_block: The parsed plugin block from the package pubspec.

    Returns:
        `struct(macos_srcs, ios_srcs, macos_includes, ios_includes,
        macos_manifests, ios_manifests, macos_podspec, ios_podspec,
        macos_podspec_error, ios_podspec_error)`.
    """
    apple_macos_srcs_dirs = []
    apple_ios_srcs_dirs = []
    apple_macos_include_dirs = []
    apple_ios_include_dirs = []

    macos_info = plugin_block.platforms.get("macos", {})
    ios_info = plugin_block.platforms.get("ios", {})
    macos_shared_darwin = macos_info.get("sharedDarwinSource", False) if macos_info else False
    ios_shared_darwin = ios_info.get("sharedDarwinSource", False) if ios_info else False

    if macos_info and macos_info.get("pluginClass", ""):
        apple_macos_srcs_dirs = _detect_apple_source_dirs(
            ctx,
            package_name,
            "macos",
            macos_shared_darwin,
        )
        apple_macos_include_dirs = _detect_apple_include_dirs(
            ctx,
            apple_macos_srcs_dirs,
            package_name,
        )

    if ios_info and ios_info.get("pluginClass", ""):
        apple_ios_srcs_dirs = _detect_apple_source_dirs(
            ctx,
            package_name,
            "ios",
            ios_shared_darwin,
        )
        apple_ios_include_dirs = _detect_apple_include_dirs(
            ctx,
            apple_ios_srcs_dirs,
            package_name,
        )

    skip_ios_vendored = getattr(getattr(ctx, "attr", None), "has_swiftpm_model", False) and (
        ctx.path("ios/" + package_name + "/Package.swift").exists or
        ctx.path("darwin/" + package_name + "/Package.swift").exists
    )
    podspecs = detect_apple_podspecs(
        ctx,
        package_name,
        apple_macos_srcs_dirs,
        apple_ios_srcs_dirs,
        macos_shared_darwin,
        ios_shared_darwin,
        skip_ios_vendored = skip_ios_vendored,
    )

    return struct(
        macos_srcs = apple_macos_srcs_dirs,
        ios_srcs = apple_ios_srcs_dirs,
        macos_includes = apple_macos_include_dirs,
        ios_includes = apple_ios_include_dirs,
        macos_manifests = podspecs.macos_manifests,
        ios_manifests = podspecs.ios_manifests,
        macos_privacy_bundles = podspecs.macos_podspec.privacy_bundles if podspecs.macos_podspec and hasattr(podspecs.macos_podspec, "privacy_bundles") else {},
        ios_privacy_bundles = podspecs.ios_podspec.privacy_bundles if podspecs.ios_podspec and hasattr(podspecs.ios_podspec, "privacy_bundles") else {},
        macos_podspec = podspecs.macos_podspec,
        ios_podspec = podspecs.ios_podspec,
        # A podspec the reader refuses refuses its platform where an Apple
        # build reaches it (`apply_apple_native_deps`), not the fetch.
        macos_podspec_error = podspecs.macos_error,
        ios_podspec_error = podspecs.ios_error,
    )

# Plugin template renderers moved out of `flutter_pub_package.bzl` (which
# must not grow): the desktop target, the srcs/hdrs glob splitter, and the
# extra-loads/extra-targets joiners the `flutter_plugin` template renders
# through. Public names with private aliases at the single load site in
# `flutter_pub_package.bzl`, since Bazel forbids importing private symbols.

def split_glob_block(srcs_dirs, src_exts, hdr_exts):
    """Format separate srcs/hdrs glob expressions for desktop plugins.

    Returns (srcs_glob, hdrs_glob) so the spoke can pass the lists to
    flutter_linux_plugin_library / flutter_windows_plugin_library
    separately — those rules require .h/.hh/.hpp on `hdrs` and the
    compilable extensions on `srcs`.

    Args:
        srcs_dirs: Package-relative source directories to sweep.
        src_exts: Compilable file extensions for `srcs`.
        hdr_exts: Header file extensions for `hdrs`.

    Returns:
        The `(srcs_glob, hdrs_glob)` expression pair.
    """
    return glob_block(srcs_dirs, src_exts), glob_block(srcs_dirs, hdr_exts)

_DESKTOP_HDR_EXTS = ("h", "hh", "hpp")
_DESKTOP_C_EXTS = ("cc", "cpp", "c")

def _format_string_list_attr(attr_name, values):
    """Renders an indented `attr_name = [...],` block, or empty when `values` is empty."""
    if not values:
        return ""
    lines = ["        " + starlark_string_literal(v) + "," for v in values]
    return "    {attr_name} = [\n{lines}\n    ],\n".format(
        attr_name = attr_name,
        lines = "\n".join(lines),
    )

def _format_linux_deps_attr(modules):
    """Renders `deps = select(...)` referencing `LINUX_PKG_CONFIG[...]` on Linux."""
    if not modules:
        return ""
    lines = ["            LINUX_PKG_CONFIG[" + starlark_string_literal(m) + "]," for m in modules]
    return (
        "    deps = select({\n" +
        '        "@platforms//os:linux": [\n' +
        "\n".join(lines) +
        "\n        ],\n" +
        '        "//conditions:default": [],\n' +
        "    }),\n"
    )

def _format_indented_list_expr(values):
    """Formats `values` as an indented Starlark string list literal."""
    lines = ["        " + starlark_string_literal(v) + "," for v in values]
    return "[\n{lines}\n    ]".format(lines = "\n".join(lines))

def _combine_glob_and_extras(glob_dirs, exts, extras):
    """Formats a `glob(...)`, optional `+ [...]`, or `[]` expression."""
    if glob_dirs and not extras:
        return glob_block(glob_dirs, exts)
    if glob_dirs and extras:
        return glob_block(glob_dirs, exts) + " + " + _format_indented_list_expr(extras)
    if extras:
        return _format_indented_list_expr(extras)
    return "[]"

def desktop_plugin_target(
        name,
        src_dir,
        platform,
        linkopts = [],
        unsupported = [],
        linux_pkg_config_modules = [],
        extra_srcs = [],
        extra_hdrs_dirs = [],
        extra_hdrs = [],
        extra_includes = []):
    """The `flutter_<platform>_plugin_library` target for one desktop platform.

    Args:
        name: Classified lock package name used as the target name prefix.
        src_dir: Plugin source directory globbed for C/C++ sources and headers,
            or `""` when sources come only from `extra_srcs`.
        platform: Desktop platform, either `"linux"` or `"windows"`.
        linkopts: Windows-only linker flags (`.lib` names) extracted from CMake
            or overridden by `windows_plugin_link_libs`.
        unsupported: Diagnostic messages for CMake constructs that could not be
            statically resolved.
        linux_pkg_config_modules: Linux-only pkg-config module keys in
            `LINUX_PKG_CONFIG` to add to `deps` under `@platforms//os:linux`.
        extra_srcs: Package-relative C/C++ source paths outside `src_dir`.
        extra_hdrs_dirs: Package-relative outside folders globbed for headers.
        extra_hdrs: Package-relative header files not under `extra_hdrs_dirs`.
        extra_includes: Additional package-relative `includes` paths.

    Returns:
        The BUILD snippet text declaring the plugin library target.
    """
    src_glob_dirs = [src_dir] if src_dir else []
    hdr_glob_dirs = src_glob_dirs + [d for d in extra_hdrs_dirs if d and d != src_dir]
    srcs = _combine_glob_and_extras(src_glob_dirs, _DESKTOP_C_EXTS, extra_srcs)
    hdrs = _combine_glob_and_extras(hdr_glob_dirs, _DESKTOP_HDR_EXTS, extra_hdrs)

    default_inc = "{platform}/include".format(platform = platform)
    includes_list = [default_inc]
    seen_inc = {default_inc: True}
    for inc in extra_includes:
        if inc and inc not in seen_inc:
            seen_inc[inc] = True
            includes_list.append(inc)
    includes_expr = starlark_string_literal(includes_list)

    extra_attrs = ""
    if platform == "linux":
        extra_attrs += _format_linux_deps_attr(linux_pkg_config_modules)
    elif platform == "windows":
        extra_attrs += _format_string_list_attr("linkopts", linkopts)
    extra_attrs += _format_string_list_attr("unsupported", unsupported)
    return """
flutter_{platform}_plugin_library(
    name = "{name}_{platform}",
    srcs = {srcs},
    hdrs = {hdrs},
    includes = {includes_expr},
{extra_attrs}    visibility = ["//visibility:public"],
)""".format(
        name = name,
        platform = platform,
        srcs = srcs,
        hdrs = hdrs,
        includes_expr = includes_expr,
        extra_attrs = extra_attrs,
    )

def plugin_extra_loads(
        apple_macos_srcs_dirs,
        apple_ios_srcs_dirs,
        linux_src_dir,
        windows_src_dir,
        hub_name = "",
        linux_pkg_config_modules = [],
        linux_has_target = False,
        windows_has_target = False):
    """The extra `load` lines a plugin spoke needs, joined for the template.

    Args:
        apple_macos_srcs_dirs: Detected macOS Apple source dirs.
        apple_ios_srcs_dirs: Detected iOS Apple source dirs.
        linux_src_dir: Linux C/C++ source dir, or "".
        windows_src_dir: Windows C/C++ source dir, or "".
        hub_name: Hub repository name, used to load `LINUX_PKG_CONFIG` when
            `linux_pkg_config_modules` is non-empty.
        linux_pkg_config_modules: Resolved Linux pkg-config module keys.
        linux_has_target: Whether a Linux plugin library target is emitted even
            when `linux_src_dir` is empty.
        windows_has_target: Whether a Windows plugin library target is emitted
            even when `windows_src_dir` is empty.

    Returns:
        The `load(...)` lines joined with newlines.
    """
    extra_loads = []
    if apple_macos_srcs_dirs or apple_ios_srcs_dirs:
        extra_loads.append('load("@rules_flutter//flutter:macos.bzl", "flutter_apple_plugin_library")')
    if linux_src_dir or linux_has_target:
        extra_loads.append('load("@rules_flutter//flutter:linux.bzl", "flutter_linux_plugin_library")')
        if linux_pkg_config_modules:
            effective_hub = hub_name or "deps"
            extra_loads.append('load("@%s//:desktop_libraries.bzl", "LINUX_PKG_CONFIG")' % effective_hub)
    if windows_src_dir or windows_has_target:
        extra_loads.append('load("@rules_flutter//flutter:windows.bzl", "flutter_windows_plugin_library")')
    return "\n".join(extra_loads)

def plugin_extra_targets(
        name,
        apple_macos_srcs_dirs,
        apple_ios_srcs_dirs,
        apple_macos_include_dirs,
        apple_ios_include_dirs,
        linux_src_dir,
        windows_src_dir,
        plugin_defines = [],
        windows_linkopts = [],
        windows_unsupported = [],
        linux_pkg_config_modules = [],
        linux_unsupported = [],
        linux_outside_srcs = [],
        linux_outside_hdr_dirs = [],
        linux_outside_hdrs = [],
        linux_extra_includes = [],
        windows_outside_srcs = [],
        windows_outside_hdr_dirs = [],
        windows_outside_hdrs = [],
        windows_extra_includes = []):
    """The per-platform plugin library targets, joined for the template.

    A plugin's Android Kotlin/Java sources are not built from the spoke: an
    app's Android side comes from its pinned Gradle model.

    Args:
        name: The pub package name used for the target names.
        apple_macos_srcs_dirs: Detected macOS Apple source dirs.
        apple_ios_srcs_dirs: Detected iOS Apple source dirs.
        apple_macos_include_dirs: SwiftPM-style public-header dirs (macOS).
        apple_ios_include_dirs: SwiftPM-style public-header dirs (iOS).
        linux_src_dir: Linux C/C++ source dir, or "".
        windows_src_dir: Windows C/C++ source dir, or "".
        plugin_defines: Preprocessor defines for the Apple libraries, in the
            order given. Empty emits no attribute.
        windows_linkopts: Linker flags for the Windows library.
        windows_unsupported: Unsupported CMake diagnostics for the Windows library.
        linux_pkg_config_modules: Linux pkg-config module keys in `LINUX_PKG_CONFIG`.
        linux_unsupported: Unsupported CMake/pkg-config diagnostics for Linux.
        linux_outside_srcs: Linux C/C++ source paths outside `linux/`.
        linux_outside_hdr_dirs: Linux outside folders globbed for headers.
        linux_outside_hdrs: Linux explicit outside headers not in globbed folders.
        linux_extra_includes: Additional Linux `includes` paths from CMake.
        windows_outside_srcs: Windows C/C++ source paths outside `windows/`.
        windows_outside_hdr_dirs: Windows outside folders globbed for headers.
        windows_outside_hdrs: Windows explicit outside headers not in globbed folders.
        windows_extra_includes: Additional Windows `includes` paths from CMake.

    Returns:
        The rendered per-platform library targets joined with newlines.
    """
    extra_targets = []
    if apple_macos_srcs_dirs:
        extra_targets.append(apple_plugin_targets(
            name,
            apple_macos_srcs_dirs,
            apple_macos_include_dirs,
            "macos",
            plugin_defines,
        ))
    if apple_ios_srcs_dirs:
        extra_targets.append(apple_plugin_targets(
            name,
            apple_ios_srcs_dirs,
            apple_ios_include_dirs,
            "ios",
            plugin_defines,
        ))
    if has_desktop_plugin_target(
        linux_src_dir,
        linux_outside_srcs,
        linux_outside_hdrs,
        linux_extra_includes,
        linux_unsupported,
    ):
        extra_targets.append(desktop_plugin_target(
            name,
            linux_src_dir,
            "linux",
            unsupported = linux_unsupported,
            linux_pkg_config_modules = linux_pkg_config_modules,
            extra_srcs = linux_outside_srcs,
            extra_hdrs_dirs = linux_outside_hdr_dirs,
            extra_hdrs = linux_outside_hdrs,
            extra_includes = linux_extra_includes,
        ))
    if has_desktop_plugin_target(
        windows_src_dir,
        windows_outside_srcs,
        windows_outside_hdrs,
        windows_extra_includes,
        windows_unsupported,
    ):
        extra_targets.append(desktop_plugin_target(
            name,
            windows_src_dir,
            "windows",
            linkopts = windows_linkopts,
            unsupported = windows_unsupported,
            extra_srcs = windows_outside_srcs,
            extra_hdrs_dirs = windows_outside_hdr_dirs,
            extra_hdrs = windows_outside_hdrs,
            extra_includes = windows_extra_includes,
        ))
    return "\n".join(extra_targets)

def _apple_swiftpm_mapping_hint(identity, product):
    """The `swift_package_product_deps` hint appended to unpinned refusals.

    Args:
        identity: The SwiftPM identity, lowercased for the suggested key.
        product: The product name, exactly as the manifest spells it.

    Returns:
        One sentence naming the mapping attribute and the key.
    """
    return ' Map it with flutter.pub(swift_package_product_deps = {"' + identity.lower() + ":" + product + '": "<label>"}).'

def _apple_swiftpm_mapped_label(product_deps, identity, product):
    """Resolve a product through the hub's `<identity>:<product>` map.

    The identity half matches case-insensitively (like the pin lookup);
    the product half matches exactly.

    Args:
        product_deps: The hub's `<identity>:<product>` -> label map.
        identity: The package identity to match.
        product: The product name to match.

    Returns:
        The mapped label string, or None.
    """
    lowered = identity.lower()
    for key in product_deps:
        colon = key.find(":")
        if colon < 0:
            continue
        if key[:colon].lower() == lowered and key[colon + 1:] == product:
            return product_deps[key]
    return None

def _apple_swiftpm_dep_mapped_label(plugin_name, dep, pkg_deps, product_deps):
    """Resolve one product dep through the hub's mapping, if it has one.

    Args:
        plugin_name: The pub plugin name, for `swiftpm_locate_package_dep`.
        dep: The parsed product dependency reference.
        pkg_deps: The manifest's parsed `.package(...)` declarations.
        product_deps: The hub's `<identity>:<product>` -> label map.

    Returns:
        The mapped label string, or None.
    """
    mapped = _apple_swiftpm_mapped_label(product_deps, dep.package, dep.name)
    if mapped != None:
        return mapped
    located = swiftpm_locate_package_dep(plugin_name, dep.package, pkg_deps)
    if located.ok:
        return _apple_swiftpm_mapped_label(product_deps, located.dep_identity, dep.name)
    return None

def _apple_swiftpm_pinned_identity(pinned, identity):
    """The resolved file's spelling of one pinned identity.

    Args:
        pinned: The pinned identities from the hub's resolved file.
        identity: The identity to match, case-insensitively.

    Returns:
        The pinned spelling, or None when the identity is not pinned.
    """
    lowered = identity.lower()
    for pin_id in pinned:
        if pin_id.lower() == lowered:
            return pin_id
    return None

def _apple_swiftpm_is_path_package(pkg_deps, package):
    """Whether a product's package resolves to a `path:` declaration.

    Args:
        pkg_deps: The manifest's parsed `.package(...)` declarations.
        package: The product's `package:` reference.

    Returns:
        True when the matching declaration is a local path package.
    """
    lowered = package.lower()
    for decl in pkg_deps:
        if decl.name:
            if decl.name.lower() == lowered and decl.ref_kind == "path":
                return True
        elif decl.ref_kind == "path":
            path = decl.ref.replace("\\", "/")
            if path[path.rfind("/") + 1:].lower() == lowered:
                return True
    return False

def _apple_swiftpm_dep_hint(plugin_name, dep, pkg_deps, pins):
    """The mapping hint for one product dep, when a mapping would fix it.

    A path dependency, a package with no declaration, and a pin that
    exists but cannot be fetched keep their own reason: a mapping is not
    the fix for those.

    Args:
        plugin_name: The pub plugin name, for messages.
        dep: The parsed product dependency reference.
        pkg_deps: The manifest's parsed `.package(...)` declarations.
        pins: `struct(resolved, pinned, unpinned, hub)`.

    Returns:
        The hint suffix, or "" when the refusal needs no hint.
    """
    if _apple_swiftpm_is_path_package(pkg_deps, dep.package):
        return ""
    located = swiftpm_locate_package_dep(plugin_name, dep.package, pkg_deps)
    if not pins.resolved:
        identity = located.dep_identity if located.ok else dep.package
        return _apple_swiftpm_mapping_hint(identity, dep.name)
    if not located.ok:
        return ""
    canonical = _apple_swiftpm_pinned_identity(pins.pinned, located.dep_identity)
    if canonical == None:
        return _apple_swiftpm_mapping_hint(located.dep_identity, dep.name)
    return ""

def _apple_swiftpm_keeps_dep(dep, pkg_deps, platform):
    """True when this platform links one plugin-target product dep.

    Drops the products the spoke never links: a `condition:` excluding
    this platform and the template's `FlutterFramework` path product
    (the rules link Flutter themselves). Same-package dependencies never
    reach here: only `.product` references are passed in.

    Args:
        dep: The parsed product dependency reference.
        pkg_deps: The manifest's parsed `.package(...)` declarations.
        platform: `"ios"` or `"macos"`, for condition filtering.

    Returns:
        True when the spoke links this product on this platform.
    """
    condition = getattr(dep, "condition", None)
    if condition != None and platform not in condition.platforms:
        return False
    if dep.package.lower() != "flutterframework":
        return True
    for decl in pkg_deps:
        if decl.name and decl.name.lower() == "flutterframework":
            return decl.ref_kind == "path"
    return False

def _apple_swiftpm_manifest_target(model, manifest_dir, srcs_dirs):
    """Find the manifest target the spoke builds from this manifest.

    Args:
        model: The parsed manifest model.
        manifest_dir: The manifest's package-relative directory.
        srcs_dirs: The platform's detected source directories.

    Returns:
        The matching target struct, or None when the manifest builds
        nothing the spoke emits.
    """
    for target in model.targets:
        if target.kind != "target":
            continue
        declared = target.path if target.path != None else "Sources/" + target.name
        normalized = swiftpm_normalize_relative_path(declared)
        if not normalized.ok:
            continue
        target_dir = manifest_dir if normalized.path == "" else manifest_dir + "/" + normalized.path
        if target_dir in srcs_dirs:
            return target
    return None

def apple_swiftpm_manifest_products(plugin_name, manifest_text, manifest_dir, srcs_dirs, platform):
    """Parse one plugin manifest down to the product dependencies it links.

    Args:
        plugin_name: The pub plugin name, for messages.
        manifest_text: The `Package.swift` text.
        manifest_dir: The manifest's package-relative directory.
        srcs_dirs: The platform's detected source directories.
        platform: `"ios"` or `"macos"`, for condition filtering.

    Returns:
        `struct(ok, error, products, pkg_deps, target, env_reads)`: `products` are
        the kept `.product` dependencies in manifest order; `pkg_deps`
        are the manifest's `.package(...)` declarations; `target` is the
        manifest target the spoke builds, or None. A manifest the parser
        cannot read is ok only when its tokens spell no `.package` at all.
        `products` also holds the `kind == "same"` dependencies that name
        no target of the manifest: products of another package by name.
    """
    parsed = parse_swiftpm_plugin_package(plugin_name, manifest_text)
    if not parsed.ok:
        if not apple_swiftpm_declares_package(manifest_text):
            return struct(ok = True, error = "", products = [], pkg_deps = [], target = None, env_reads = [])
        return struct(ok = False, error = parsed.error, products = [], pkg_deps = [], target = None, env_reads = [])
    target = _apple_swiftpm_manifest_target(parsed.model, manifest_dir, srcs_dirs)
    if target == None:
        return struct(ok = True, error = "", products = [], pkg_deps = parsed.model.pkg_deps, target = None, env_reads = parsed.model.env_reads)
    local = [other.name.lower() for other in parsed.model.targets if other.name]
    pkgs = parsed.model.pkg_deps
    products = [
        dep
        for dep in target.deps
        if apple_swiftpm_names_product(dep, local) and _apple_swiftpm_keeps_dep(dep, pkgs, platform)
    ]
    return struct(ok = True, error = "", products = products, pkg_deps = parsed.model.pkg_deps, target = target, env_reads = parsed.model.env_reads)

def _apple_swiftpm_linked_dep(plugin_name, dep, pkg_deps, product_deps):
    """The product dependency one kept target dependency links.

    A product reference links as written; a by-name reference becomes the
    product of the declared package that owns it, or fails the fetch.

    Args:
        plugin_name: The pub plugin name, for messages.
        dep: The kept dependency reference (`kind` product or same).
        pkg_deps: The manifest's parsed `.package(...)` declarations.
        product_deps: The hub's `<identity>:<product>` -> label map.

    Returns:
        `struct(ok, error, dep)`.
    """
    if dep.kind == "product":
        return struct(ok = True, error = "", dep = dep)

    def is_mapped(package, product):
        """Whether the hub maps this product of this package."""
        probe = struct(package = package, name = product)
        return _apple_swiftpm_dep_mapped_label(plugin_name, probe, pkg_deps, product_deps) != None

    return apple_swiftpm_resolve_byname(plugin_name, dep, pkg_deps, is_mapped)

def _apple_swiftpm_labels_for_products(plugin_name, manifest_dir, srcs_dirs, platform, pins, prepared, product_deps):
    """Resolve one manifest's kept product dependencies to spoke labels.

    Args:
        plugin_name: The pub plugin name, for messages.
        manifest_dir: The manifest's package-relative directory.
        srcs_dirs: The platform's detected source directories.
        platform: `"ios"` or `"macos"`, for condition filtering.
        pins: `struct(resolved, pinned, unpinned, hub)`.
        prepared: The `apple_swiftpm_manifest_products` result.
        product_deps: The hub's `<identity>:<product>` -> label map.

    Returns:
        `struct(ok, error, labels)`: the spoke dep labels in manifest
        order, deduplicated.
    """
    labels = []
    seen = {}
    for listed in prepared.products:
        linked = _apple_swiftpm_linked_dep(plugin_name, listed, prepared.pkg_deps, product_deps)
        if not linked.ok:
            return struct(ok = False, error = linked.error, labels = [])
        dep = linked.dep
        mapped = _apple_swiftpm_dep_mapped_label(plugin_name, dep, prepared.pkg_deps, product_deps)
        if mapped != None:
            selected = struct(ok = True, error = "", labels = [mapped])
        else:
            synthetic = _apple_swiftpm_synthetic_manifest(prepared.target, prepared.pkg_deps, dep)
            selected = _select_apple_swiftpm_deps(plugin_name, synthetic, manifest_dir, srcs_dirs, platform, pins)
            if not selected.ok:
                hint = _apple_swiftpm_dep_hint(plugin_name, dep, prepared.pkg_deps, pins)
                if hint:
                    selected = struct(ok = False, error = selected.error + hint, labels = [])
        if not selected.ok:
            return struct(ok = False, error = selected.error, labels = [])
        for label in selected.labels:
            if label not in seen:
                seen[label] = True
                labels.append(label)
    return struct(ok = True, error = "", labels = labels)

def select_apple_swiftpm_deps(plugin_name, manifest_text, manifest_dir, srcs_dirs, platform, pins, product_deps = {}):
    """Read one plugin manifest's SwiftPM product links for one platform.

    Parses the manifest with the lenient plugin entry point (target
    settings, such as `resources` or `swiftSettings`, are skipped: they
    cannot change the dependency list, and the spoke keeps its own source,
    header and privacy-manifest detection), finds the plugin target the
    spoke builds, and resolves its `.product(name:package:)`
    dependencies (matched as in step 1) to a mapped label, a sibling
    plugin library or the hub's pinned repositories, keeping only the
    products whose `condition:` allows this platform. Same-package
    dependencies and the template's `FlutterFramework` path product are
    skipped, so a manifest from Flutter's plugin template links nothing.
    A manifest the parser cannot read fails only when its text declares
    a package dependency at all (its tokens spell `.package`): a
    dependency-free manifest keeps building exactly as today. The
    resolved-file refusal applies only when a product this platform
    actually links needs a SwiftPM package, and names that package; a
    sibling plugin path dependency resolves without one.

    Args:
        plugin_name: The pub plugin name, for messages.
        manifest_text: The `Package.swift` text.
        manifest_dir: The manifest's package-relative directory.
        srcs_dirs: The platform's detected source directories.
        platform: `"ios"` or `"macos"`, for condition filtering.
        pins: `struct(resolved, pinned, unpinned, hub, lock_packages,
            lock_label)` (see the resolver).
        product_deps: The hub's `<identity>:<product>` -> label map. A
            mapped product resolves before both unpinned refusals.

    Returns:
        `struct(ok, error, labels)`: the spoke dep labels in manifest
        order, deduplicated.
    """
    prepared = apple_swiftpm_manifest_products(plugin_name, manifest_text, manifest_dir, srcs_dirs, platform)
    if not prepared.ok:
        return struct(ok = False, error = prepared.error, labels = [])
    return _apple_swiftpm_labels_for_products(
        plugin_name,
        manifest_dir,
        srcs_dirs,
        platform,
        pins,
        prepared,
        product_deps,
    )

def apple_swiftpm_pins(
        resolved_content,
        checksums_content,
        resolved_label,
        checksums_label,
        hub_name,
        lock_packages = [],
        lock_label = "",
        scc_targets = {},
        find_package = None):
    """Assemble one plugin's view of the hub's SwiftPM pins.

    The resolved file supplies the pinned identities and revisions; the
    checksum file supplies the digests. Every pin that cannot be fetched
    gets its refusal in `unpinned`, so a product this plugin links fails
    while reading its manifest, before any archive is downloaded, naming
    the plugin, its manifest and the missing checksum entry.

    Args:
        resolved_content: The hub's `Package.resolved` text.
        checksums_content: The hub's checksum table text, or None.
        resolved_label: The resolved label, for messages.
        checksums_label: The checksum-file label, for messages.
        hub_name: The `flutter.pub` hub name.
        lock_packages: The package names in the hub's `pubspec.lock`.
        lock_label: The hub's `pubspec.lock` label, for messages.
        scc_targets: Mapping `package -> "@<scc_repo>//:<package>"` for SCC members.
        find_package: A spoke's `hub_package_finder`, used instead of
            `lock_packages` and `scc_targets` when given.

    Returns:
        `struct(ok, error, pins)`: `pins` is
        `struct(resolved, pinned, unpinned, hub, lock_packages,
        lock_label, scc_targets)` for the plugin's manifest reader.
    """
    pins = read_swiftpm_pins(resolved_content, resolved_label)
    if not pins.ok:
        return struct(ok = False, error = pins.error, pins = None)
    sha256_by_identity = {}
    if checksums_content != None:
        checksums = read_swiftpm_checksums(checksums_content, checksums_label)
        if not checksums.ok:
            return struct(ok = False, error = checksums.error, pins = None)
        sha256_by_identity = checksums.sha256_by_identity
    return struct(
        ok = True,
        error = "",
        pins = struct(
            resolved = resolved_label,
            pinned = sorted([pin.identity for pin in pins.pins]),
            unpinned = swiftpm_unpinned_errors(pins.pins, sha256_by_identity, hub_name, resolved_label),
            hub = hub_name,
            lock_packages = lock_packages,
            lock_label = lock_label,
            scc_targets = scc_targets,
            find_package = find_package,
        ),
    )

def _apple_swiftpm_pins(ctx, resolved_label, checksums_label, hub_name):
    """Read the hub's pin and checksum files for one plugin's links.

    Both labels come from the `flutter.pub` tag and are repository
    attributes of every pub spoke, but an unread label does not make a
    spoke depend on the file. This function reads them only after a
    `Package.swift` is found, so a pure-Dart spoke keeps its marker when
    a pin or a checksum is added, removed or changed. A plugin that
    links a pin reads the checksum table, so changing that pin's digest
    re-fetches the plugin and its refusal names the missing entry. The
    hub's package list is not read here: `find_package`
    (`hub_package_finder`) reads it only for a sibling plugin that is not
    one of the plugin's own dependencies.

    Args:
        ctx: The spoke's repository context.
        resolved_label: The hub's `swift_package_resolved` label, or None.
        checksums_label: The hub's checksum-file label, or None.
        hub_name: The `flutter.pub` hub name.

    Returns:
        `(pins, error)`: `struct(resolved, pinned, unpinned, hub,
        lock_label, find_package)` for the plugin's manifest
        reader, or None and the refusal.
    """
    find_package = hub_package_finder(ctx)
    lock_label = str(ctx.attr.pubspec_lock) if ctx.attr.pubspec_lock != None else ""
    if resolved_label == None:
        return struct(
            resolved = "",
            pinned = [],
            unpinned = {},
            hub = hub_name,
            lock_label = lock_label,
            find_package = find_package,
        ), None
    label = str(resolved_label)
    checksums_content = ctx.read(checksums_label) if checksums_label != None else None
    checksums_text = str(checksums_label) if checksums_label != None else ""
    built = apple_swiftpm_pins(
        ctx.read(resolved_label),
        checksums_content,
        label,
        checksums_text,
        hub_name,
        lock_label = lock_label,
        find_package = find_package,
    )
    if not built.ok:
        return None, built.error
    return built.pins, None

def _apple_swiftpm_product_deps(ctx, native_deps_label, hub_name, platform = "ios"):
    """Read the hub's iOS/macOS native-deps mapping for one plugin's links.

    The label is a constant repository attribute of every pub spoke, but
    an unread label does not make a spoke depend on the file. This
    function is called only after a manifest yields at least one kept
    product dependency, so a pure-Dart spoke, or an Apple plugin with no
    manifest or no product dependency, keeps its marker when a mapping is
    added, removed or changed.

    Args:
        ctx: The spoke's repository context.
        native_deps_label: The hub's `ios_native_deps` label, or None.
        hub_name: The `flutter.pub` hub name, for messages.
        platform: `"ios"` or `"macos"`.

    Returns:
        `(product_deps, error)`: the hub's `<identity>:<product>` -> label
        map, or None and the refusal.
    """
    if native_deps_label == None:
        return {}, None
    label = str(native_deps_label)
    if not ctx.path(native_deps_label).exists:
        return None, (
            "flutter.pub hub {hub}: its iOS native-deps file {label} is " +
            "missing: regenerate the hub."
        ).format(hub = repr(hub_name), label = label)
    built = read_ios_native_deps(ctx.read(native_deps_label), label, hub_name, platform = platform)
    if not built.ok:
        return None, built.error
    return built.product_deps, None

def apple_refused(errors, platform, message):
    """Fails with `message`, or records it under `platform` when given `errors`.

    A spoke records the refusals of its Apple side instead of failing its
    fetch, so a build for another platform never depends on that side being
    readable: the refusal is raised where an Apple target analyses it.

    Args:
        errors: None, or the dict of platform to its first refusal.
        platform: `"ios"` or `"macos"`.
        message: The refusal.

    Returns:
        No labels.
    """
    if errors == None:
        fail(message)
    if platform not in errors:
        errors[platform] = message
    return []

def _detect_apple_swiftpm_platform(
        ctx,
        package_name,
        platform,
        srcs_dirs,
        resolved_label,
        checksums_label,
        native_deps_label,
        hub_name,
        errors = None):
    """Collect one platform's SwiftPM product labels.

    Reads the platform's `<platform>/<pkg>/Package.swift` and the shared
    `darwin/<pkg>/Package.swift` when present. The resolved and checksum
    files are read only after a manifest is found; the native-deps map is
    read only when that manifest yields a product dependency, so a plugin
    without one never depends on the hub's pin list, checksum table or
    mapping. The spoke never downloads anything itself. A refusal fails the
    fetch, or, given `errors`, is recorded there under the platform and the
    platform gets no labels.

    Args:
        ctx: The spoke's repository context.
        package_name: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        srcs_dirs: The platform's detected source directories.
        resolved_label: The hub's `swift_package_resolved` label, or None.
        checksums_label: The hub's checksum-file label, or None.
        native_deps_label: The hub's `ios_native_deps` label, or None.
        hub_name: The `flutter.pub` hub name, for dep labels.
        errors: None to fail on a refusal, or a dict that receives it under
            `platform`.

    Returns:
        The platform's spoke dep labels, deduplicated.
    """
    labels = []
    if not srcs_dirs:
        return labels
    pins = None
    product_deps = None
    seen = {}
    for manifest_dir in [platform + "/" + package_name, "darwin/" + package_name]:
        manifest = manifest_dir + "/Package.swift"
        if not ctx.path(manifest).exists:
            continue
        if pins == None:
            pins, error = _apple_swiftpm_pins(ctx, resolved_label, checksums_label, hub_name)
            if error:
                return apple_refused(errors, platform, error)
        prepared = apple_swiftpm_manifest_products(package_name, ctx.read(manifest), manifest_dir, srcs_dirs, platform)
        if not prepared.ok:
            return apple_refused(errors, platform, prepared.error)
        env_error = swiftpm_env_set_error(package_name, prepared.env_reads, ctx, True)
        if env_error:
            return apple_refused(errors, platform, env_error)
        if not prepared.products:
            continue
        if product_deps == None:
            product_deps, error = _apple_swiftpm_product_deps(ctx, native_deps_label, hub_name, platform = platform)
            if error:
                return apple_refused(errors, platform, error)
        selected = _apple_swiftpm_labels_for_products(
            package_name,
            manifest_dir,
            srcs_dirs,
            platform,
            pins,
            prepared,
            product_deps,
        )
        if not selected.ok:
            return apple_refused(errors, platform, selected.error)
        for label in selected.labels:
            if label not in seen:
                seen[label] = True
                labels.append(label)
    return labels

def detect_apple_swiftpm_deps(ctx, package_name, apple, errors = None):
    """Link the plugin's `Package.swift` products for both Apple platforms.

    Args:
        ctx: The spoke's repository context, carrying the hub's resolved
            label, checksum-file label, native-deps label and name.
        package_name: The pub plugin name.
        apple: The `detect_apple_plugin_sources` struct.
        errors: None to fail on a `Package.swift` refusal, or a dict that
            receives it under the platform.

    Returns:
        `struct(macos, ios)`: The per-platform spoke dep label lists.
    """
    plugin_deps = ctx.attr.plugin_native_deps if hasattr(ctx.attr, "plugin_native_deps") else None
    mapped = mapped_apple_plugin_deps(
        str(plugin_deps) if plugin_deps else None,
        apple.macos_srcs,
        apple.ios_srcs,
    )
    if mapped.mapped:
        return struct(macos = mapped.macos, ios = mapped.ios)

    def detect_platform(*args):
        return _detect_apple_swiftpm_platform(errors = errors, *args)

    resolved, sha = ctx.attr.package_resolved, ctx.attr.package_sha256
    ndeps, hub = ctx.attr.ios_native_deps, ctx.attr.hub_name
    return struct(
        macos = detect_platform(
            ctx,
            package_name,
            "macos",
            apple.macos_srcs,
            resolved,
            sha,
            ndeps,
            hub,
        ),
        ios = detect_platform(
            ctx,
            package_name,
            "ios",
            apple.ios_srcs,
            resolved,
            sha,
            ndeps,
            hub,
        ),
    )

def with_apple_resource_libs(content, package_name, platform):
    """Name the resource target of a model library in the plugin's `<platform>_libs`.

    The device library emits `_<name>__apple_resources` when it has model packages; it carries their
    resource bundles. It is listed under the Apple platform's condition, with the branch that leaves
    the device library out (a model's pods) empty, so `flutter_plugin` on Linux needs no Apple
    toolchain. Content without a `flutter_plugin` call is left as it is.

    Args:
        content: The rendered spoke BUILD content.
        package_name: The pub plugin name.
        platform: `"ios"` or `"macos"`.

    Returns:
        The patched BUILD content.
    """
    marker = 'flutter_plugin(\n    name = "{name}",\n'.format(name = package_name)
    head, sep, tail = content.partition(marker)
    if not sep:
        return content
    attr_prefix = "    {platform}_libs = ".format(platform = platform)
    if attr_prefix in tail.partition("\n)")[0]:
        return content

    # The branch is refined by the model's setting, as in `apple_libs`.
    attr = """    {platform}_libs = select({{
        "@platforms//os:{platform}": [":_{name}_apple_{platform}__apple_resources"],
{no_xcode_branch}{model_branch}        "//conditions:default": [],
    }}),
""".format(
        platform = platform,
        name = package_name,
        no_xcode_branch = _NO_XCODE_BRANCH if platform == "macos" else "",
        model_branch = _MODEL_BRANCH,
    )
    return head + sep + attr + tail

def _with_apple_swiftpm_platform_deps(content, package_name, platform, labels):
    """Splice one platform's labels into its library block.

    The `flutter_apple_plugin_library` block gains a `deps = [...]`
    entry (and `dep_modules = True` when a label is a model target) before its `visibility`. The block must be present: labels
    only exist when the platform built sources, which always renders
    the library.

    Args:
        content: The rendered spoke BUILD content.
        package_name: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        labels: The platform's spoke dep labels.

    Returns:
        The patched BUILD content.
    """
    deps_block = "    deps = [\n"
    for label in sorted(labels):
        deps_block += "        " + starlark_string_literal(label) + ",\n"
    deps_block += "    ],\n"

    # The plugin's Objective-C sources may `@import` the modules of a package that comes from the
    # model; an app without a model has no module map to hand over, and so no extra action.
    if [label for label in labels if swiftpm_is_model_label(label)]:
        deps_block += "    dep_modules = True,\n"

        # SwiftPM defines `SWIFT_PACKAGE` in every target of a package, and a plugin's sources choose by it
        # between `import <its Objective-C target>` and a CocoaPods import (`sentry_flutter`).
        deps_block += "    copts = [\"-DSWIFT_PACKAGE\"],\n"
        content = with_apple_resource_libs(content, package_name, platform)
    target = "{name}_apple_{platform}".format(name = package_name, platform = platform)
    marker = '    name = "{target}",\n'.format(target = target)
    head, sep, tail = content.partition(marker)
    vis_head, vis_sep, vis_tail = tail.partition("\n    visibility = ")
    if not sep or not vis_sep:
        fail(
            "Flutter plugin {plugin}: expected a `{target}` library target to carry its SwiftPM dependencies.".format(
                plugin = repr(package_name),
                target = target,
            ),
        )
    return head + sep + vis_head + "\n" + deps_block + vis_sep + vis_tail

_IOS_BRANCH_PREFIX = '        "@platforms//os:ios": '
_MODEL_IOS_BRANCH_PREFIX = '        "@rules_flutter//flutter/private/settings:plugins_from_model_ios_on": '

def _ios_branch_for_model(part):
    select_idx = part.rfind("select({\n")
    if select_idx == -1:
        return ""
    body = part[select_idx + len("select({\n"):]
    if _MODEL_IOS_BRANCH_PREFIX in body:
        return ""
    ios_idx = body.rfind(_IOS_BRANCH_PREFIX)
    if ios_idx == -1:
        return ""
    ios_value = body[ios_idx + len(_IOS_BRANCH_PREFIX):]
    for line in ios_value.split("\n")[1:]:
        if line.startswith('        "'):
            return ""
    return _MODEL_IOS_BRANCH_PREFIX + ios_value

def keep_apple_own_ios_library(content):
    """Preserve a SwiftPM plugin's iOS spoke library under `plugins_from_model`.

    In mixed-mode apps (`flutter.pub(swiftpm_model = ...)` with
    `apple_model.pin(swiftpm_model = ...)`), CocoaPods skips plugins that ship an
    iOS or Darwin `Package.swift`, so only plugins without a `Package.swift` come
    from the model's pods. Leaving only `_MODEL_BRANCH` would drop both the
    plugin's native iOS library (`apple_libs`, `ios_libs`) and privacy manifest
    (`apple_privacy_files`) under `@apple_model` apps, while dropping
    `_MODEL_BRANCH` entirely would re-enable macOS/desktop targets when debug
    `module_deps` sets `plugins_from_model = True` on the host platform. Add a
    more-specific `plugins_from_model_ios_on` branch mirroring `@platforms//os:ios`
    while keeping `plugins_from_model_on: []`. Idempotent.

    Args:
        content: The rendered spoke BUILD content.

    Returns:
        The BUILD content with `plugins_from_model_ios_on` preserving iOS branches.
    """
    for model_branch in (_MODEL_BRANCH, _MODEL_DICT_BRANCH):
        if model_branch not in content:
            continue
        parts = content.split(model_branch)
        out = []
        for part in parts[:-1]:
            out.append(part + _ios_branch_for_model(part) + model_branch)
        out.append(parts[-1])
        content = "".join(out)
    return content

def with_apple_swiftpm_deps(content, package_name, macos_labels, ios_labels):
    """Splice SwiftPM product labels into the rendered Apple library targets.

    `make_flutter_plugin_build_content`'s signature is frozen, so the
    per-platform labels land here, after rendering. A platform with no
    labels leaves its blocks untouched, so spokes without a `Package.swift`
    render byte-identical content.

    Args:
        content: The rendered spoke BUILD content.
        package_name: The pub plugin name.
        macos_labels: The macOS SwiftPM spoke dep labels.
        ios_labels: The iOS SwiftPM spoke dep labels.

    Returns:
        The patched BUILD content.
    """
    if macos_labels:
        content = _with_apple_swiftpm_platform_deps(content, package_name, "macos", macos_labels)
    if ios_labels:
        content = _with_apple_swiftpm_platform_deps(content, package_name, "ios", ios_labels)

        # A plugin built from its SwiftPM packages keeps its own library (and privacy manifest) in an app
        # that takes its CocoaPods plugins from a model: only the pods' plugins give theirs up.
        content = keep_apple_own_ios_library(content)
    return content
