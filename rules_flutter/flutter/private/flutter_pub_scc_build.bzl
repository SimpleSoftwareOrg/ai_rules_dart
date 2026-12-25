"""BUILD file content generators for merged SCC spoke repositories.

Renders root spoke BUILD files, member BUILD files, and member android/BUILD.bazel
targets for strongly connected component (SCC) pub packages.
"""

# buildifier: disable=bzl-visibility
load(
    "@rules_dart//dart/pub/internal:pub_lock_scc.bzl",
    "make_dart_package_member_build_content",
)
load(
    "//flutter/private:flutter_pub_apple.bzl",
    "apple_plugin_targets",
    "desktop_plugin_target",
    "has_desktop_plugin_target",
    "plugin_apple_libs_arg",
    "plugin_desktop_libs_arg",
    "plugin_extra_loads",
    "plugin_privacy_files_arg",
)
load(
    "//flutter/private:flutter_pub_package_helpers.bzl",
    "NO_LIBRARY_DIGESTS_PACKAGE",
    "format_spoke_data_attr",
    "make_flutter_test_package_bzl_content",
)
load("//flutter/private:starlark_literal.bzl", "starlark_string_literal")

visibility(["//flutter/..."])

def scc_flutter_test_package_bzl_content(ctx = None, suite_host = False):
    """Returns the `flutter_test_package.bzl` content for a `test` SCC member.

    Args:
        ctx: The repository or module context, forwarded to pick the runner providers' `.bzl`.
        suite_host: Whether `@rules_dart` supports `suite_host` on `dart_test_package`.

    Returns:
        The Starlark source string.
    """
    return make_flutter_test_package_bzl_content(forward_flutter_providers = True, ctx = ctx, suite_host = suite_host)

def _dedupe_labels(labels):
    """Deduplicates a label list while preserving order."""
    seen = {}
    out = []
    for label in labels:
        if label not in seen:
            seen[label] = True
            out.append(label)
    return out

def _split_loads_and_body(content):
    """Splits top-level `load(...)` blocks from the remaining BUILD body."""
    loads = []
    body = []
    depth = 0
    current = []
    for line in content.split("\n"):
        if not current and not line.strip().startswith("load("):
            body.append(line)
            continue
        current.append(line)
        depth += line.count("(") - line.count(")")
        if depth <= 0:
            loads.append("\n".join(current))
            current = []
            depth = 0
    return loads, "\n".join(body).strip()

def _merge_load_blocks(blocks):
    """Deduplicates `load(...)` blocks while preserving first-seen order."""
    seen = {}
    out = []
    for block in blocks:
        if block and block not in seen:
            seen[block] = True
            out.append(block)
    return "\n".join(out)

def make_scc_merged_spoke_build_content(repo_name, members, dep_labels, apple_aliases = [], env_keys = False, library_digests = True):
    """Generates the root BUILD.bazel content of a merged SCC spoke repository.

    Args:
        repo_name: The spoke repository name.
        members: Sorted list of member names in the SCC.
        dep_labels: Dependencies leaving the SCC.
        apple_aliases: Optional alias declarations for Apple/desktop targets.
        env_keys: When True, load `ENV_KEYS` from `:env_keys.bzl` and pass
            `env_keys = ENV_KEYS` to the merged `dart_library`.
        library_digests: When False, emit
            `package(features = ["-_rules_dart_library_digests"])` so the
            merged package declares no per-library digest files.

    Returns:
        The content string for the root BUILD.bazel file.
    """
    unique_deps = _dedupe_labels(dep_labels)
    member_lines = [
        "        " + starlark_string_literal(
            "//test:test_library" if m == "test" else "//{m}:{m}".format(m = m),
        ) + ","
        for m in members
    ]
    members_block = "    members = [\n{}\n    ],\n".format("\n".join(member_lines))

    deps_block = ""
    if unique_deps:
        dep_lines = ["        " + starlark_string_literal(dep) + "," for dep in unique_deps]
        deps_block = "    deps = [\n{}\n    ],\n".format("\n".join(dep_lines))

    scc_member_info_lines = [
        "        " + starlark_string_literal("//{m}:_flutter_info".format(m = m)) + ","
        for m in members
    ]
    scc_members_block = "    scc_members = [\n{}\n    ],\n".format("\n".join(scc_member_info_lines))

    targets = []
    alias_lines = [
        """alias(
    name = "{repo_name}",
    actual = ":merged",
    visibility = ["//visibility:public"],
)""".format(repo_name = repo_name),
    ]
    for m in members:
        target_name = "_test_member" if m == "test" else m
        targets.append("""flutter_pub_scc_member_target(
    name = "{target_name}",
    package_name = "{m}",
    library = ":merged",
    member_info = "//{m}:_flutter_info",
{scc_members}{deps}    visibility = ["//visibility:public"],
)""".format(
            target_name = target_name,
            m = m,
            scc_members = scc_members_block,
            deps = deps_block,
        ))
        if m == "test":
            alias_lines.append("""alias(
    name = "test",
    actual = "//test:test",
    visibility = ["//visibility:public"],
)""")

    for alias_target in apple_aliases:
        alias_lines.append(alias_target)

    env_keys_load = 'load(":env_keys.bzl", "ENV_KEYS")\n' if env_keys else ""
    env_keys_block = "    env_keys = ENV_KEYS,\n" if env_keys else ""
    package_block = "" if library_digests else NO_LIBRARY_DIGESTS_PACKAGE

    # The runner's targets lie in the member's own package and depend on the merged library.
    visibility_block = "    visibility = [\"//test:__pkg__\"],\n" if "test" in members else ""

    return """load("@rules_dart//dart:defs.bzl", "dart_library")
load("@rules_flutter//flutter/internal:utils.bzl", "flutter_pub_scc_member_target")
{env_keys_load}
{package_block}dart_library(
    name = "merged",
{members}{deps}{env_keys}{visibility})

{targets}

{aliases}
""".format(
        env_keys_load = env_keys_load,
        package_block = package_block,
        members = members_block,
        deps = deps_block,
        env_keys = env_keys_block,
        visibility = visibility_block,
        targets = "\n\n".join(targets),
        aliases = "\n\n".join(alias_lines),
    )

def _format_scc_pub_attrs(assets):
    """Formats the member's `data`: the files its pubspec names."""
    if not assets:
        return ""
    return format_spoke_data_attr(assets.data_patterns)

def _apple_macos_privacy(apple):
    """Reads macOS privacy manifest paths from `apple`."""
    if not apple:
        return []
    if hasattr(apple, "macos_manifests") and apple.macos_manifests != None:
        return apple.macos_manifests
    if hasattr(apple, "macos_privacy") and apple.macos_privacy != None:
        return apple.macos_privacy
    return []

def _apple_ios_privacy(apple):
    """Reads iOS privacy manifest paths from `apple`."""
    if not apple:
        return []
    if hasattr(apple, "ios_manifests") and apple.ios_manifests != None:
        return apple.ios_manifests
    if hasattr(apple, "ios_privacy") and apple.ios_privacy != None:
        return apple.ios_privacy
    return []

def _apple_macos_privacy_bundles(apple):
    """Reads macOS `{manifest_path: bundle_name}` from `apple`."""
    if apple and hasattr(apple, "macos_privacy_bundles") and apple.macos_privacy_bundles != None:
        return apple.macos_privacy_bundles
    return {}

def _apple_ios_privacy_bundles(apple):
    """Reads iOS `{manifest_path: bundle_name}` from `apple`."""
    if apple and hasattr(apple, "ios_privacy_bundles") and apple.ios_privacy_bundles != None:
        return apple.ios_privacy_bundles
    return {}

def _render_dart_member_content(package_name, language_version, version, plugin, assets = None, suite_host = False):
    """Renders the `dart_package_member` block (and `test` runner when needed).

    The member's `data` holds the files its pubspec names (`assets`), as a
    single package spoke's library does: the merged library's `DartInfo` is
    what an app's bundle reads a package's files from.
    """
    hook_error = plugin.hook_error if plugin and hasattr(plugin, "hook_error") else ""
    link_hook = plugin.link_hook if plugin and hasattr(plugin, "link_hook") else ""
    package_files = plugin.package_files if plugin and hasattr(plugin, "package_files") else None
    if assets and assets.data_patterns:
        base = package_files if package_files != None else ["pubspec.yaml", "LICENSE*"]
        package_files = base + [p for p in assets.data_patterns if p not in base]
    extra = {"suite_host": True} if suite_host and package_name == "test" else {}
    if package_files != None:
        content = make_dart_package_member_build_content(
            package_name,
            language_version,
            merged_label = "//:merged",
            version = version,
            hook_error = hook_error,
            link_hook = link_hook,
            package_files = package_files,
            **extra
        )
    else:
        content = make_dart_package_member_build_content(
            package_name,
            language_version,
            merged_label = "//:merged",
            version = version,
            hook_error = hook_error,
            link_hook = link_hook,
            **extra
        )
    if package_name != "test":
        return content
    old_block = 'dart_test_package(\n    name = "test",\n    library = "//:merged",'
    if suite_host:
        head, _, tail = content.partition(old_block)
        new_tail = tail.replace(
            '    visibility = ["//visibility:public"],\n)',
            '    visibility = ["//visibility:private"],\n)\n\n' +
            'flutter_test_package(\n    name = "test",\n    library = "//:_test_member",\n' +
            '    runner = ":_test_runner_pkg",\n    visibility = ["//visibility:public"],\n)',
            1,
        )
        patched = head + 'dart_test_package(\n    name = "_test_runner_pkg",\n    library = "//:merged",' + new_tail
    else:
        patched = content.replace(
            '    "dart_test_package",\n',
            "",
        ).replace(
            old_block,
            'flutter_test_package(\n    name = "test",\n    library = "//:_test_member",',
        )
    return 'load(":flutter_test_package.bzl", "flutter_test_package")\n' + patched

def _member_extra_targets(
        package_name,
        apple,
        desktop,
        defines,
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
    """Renders Apple and desktop plugin library targets for one SCC member."""
    extra_targets = []
    if apple and apple.macos_srcs:
        extra_targets.append(
            apple_plugin_targets(package_name, apple.macos_srcs, apple.macos_includes, "macos", defines),
        )
    if apple and apple.ios_srcs:
        extra_targets.append(apple_plugin_targets(package_name, apple.ios_srcs, apple.ios_includes, "ios", defines))
    linux_src = desktop.linux if desktop else ""
    windows_src = desktop.windows if desktop else ""
    if has_desktop_plugin_target(
        linux_src,
        linux_outside_srcs,
        linux_outside_hdrs,
        linux_extra_includes,
        linux_unsupported,
    ):
        extra_targets.append(desktop_plugin_target(
            package_name,
            linux_src,
            "linux",
            unsupported = linux_unsupported,
            linux_pkg_config_modules = linux_pkg_config_modules,
            extra_srcs = linux_outside_srcs,
            extra_hdrs_dirs = linux_outside_hdr_dirs,
            extra_hdrs = linux_outside_hdrs,
            extra_includes = linux_extra_includes,
        ))
    if has_desktop_plugin_target(
        windows_src,
        windows_outside_srcs,
        windows_outside_hdrs,
        windows_extra_includes,
        windows_unsupported,
    ):
        extra_targets.append(desktop_plugin_target(
            package_name,
            windows_src,
            "windows",
            linkopts = windows_linkopts,
            unsupported = windows_unsupported,
            extra_srcs = windows_outside_srcs,
            extra_hdrs_dirs = windows_outside_hdr_dirs,
            extra_hdrs = windows_outside_hdrs,
            extra_includes = windows_extra_includes,
        ))
    return ("\n" + "\n".join(extra_targets) + "\n") if extra_targets else ""

def make_scc_member_build_content(
        package_name,
        language_version,
        version = "",
        plugin = None,
        assets = None,
        apple = None,
        desktop = None,
        suite_host = False):
    """Generates the BUILD.bazel content for one member of an SCC spoke.

    Args:
        package_name: The member package name.
        language_version: The Dart language version.
        version: Optional package version string.
        plugin: Optional plugin/hook metadata struct.
        assets: Optional asset inputs struct.
        apple: Optional Apple sources detection struct.
        desktop: Optional desktop plugin detection struct.
        suite_host: Whether `@rules_dart` supports `suite_host` on `dart_test_package`.

    Returns:
        The content string for the member BUILD.bazel file.
    """
    macos_srcs = apple.macos_srcs if apple else []
    ios_srcs = apple.ios_srcs if apple else []
    linux_src = desktop.linux if desktop else ""
    windows_src = desktop.windows if desktop else ""
    defines = plugin.defines if plugin and hasattr(plugin, "defines") else []
    windows_linkopts = plugin.windows_linkopts if plugin and hasattr(plugin, "windows_linkopts") else []
    windows_unsupported = plugin.windows_unsupported if plugin and hasattr(plugin, "windows_unsupported") else []
    hub_name = plugin.hub_name if plugin and hasattr(plugin, "hub_name") else ""
    linux_pkg_config_modules = plugin.linux_pkg_config_modules if plugin and hasattr(plugin, "linux_pkg_config_modules") else []
    linux_unsupported = plugin.linux_unsupported if plugin and hasattr(plugin, "linux_unsupported") else []
    linux_outside_srcs = plugin.linux_outside_srcs if plugin and hasattr(plugin, "linux_outside_srcs") else []
    linux_outside_hdr_dirs = plugin.linux_outside_hdr_dirs if plugin and hasattr(plugin, "linux_outside_hdr_dirs") else []
    linux_outside_hdrs = plugin.linux_outside_hdrs if plugin and hasattr(plugin, "linux_outside_hdrs") else []
    linux_extra_includes = plugin.linux_extra_includes if plugin and hasattr(plugin, "linux_extra_includes") else []
    windows_outside_srcs = plugin.windows_outside_srcs if plugin and hasattr(plugin, "windows_outside_srcs") else []
    windows_outside_hdr_dirs = plugin.windows_outside_hdr_dirs if plugin and hasattr(plugin, "windows_outside_hdr_dirs") else []
    windows_outside_hdrs = plugin.windows_outside_hdrs if plugin and hasattr(plugin, "windows_outside_hdrs") else []
    windows_extra_includes = plugin.windows_extra_includes if plugin and hasattr(plugin, "windows_extra_includes") else []
    platforms_json = plugin.platforms_json if plugin and hasattr(plugin, "platforms_json") else ""

    linux_has_target = has_desktop_plugin_target(
        linux_src,
        linux_outside_srcs,
        linux_outside_hdrs,
        linux_extra_includes,
        linux_unsupported,
    )
    windows_has_target = has_desktop_plugin_target(
        windows_src,
        windows_outside_srcs,
        windows_outside_hdrs,
        windows_extra_includes,
        windows_unsupported,
    )

    dart_content = _render_dart_member_content(package_name, language_version, version, plugin, assets, suite_host = suite_host)
    dart_loads, dart_body = _split_loads_and_body(dart_content)
    extra_loads, _ = _split_loads_and_body(plugin_extra_loads(
        macos_srcs,
        ios_srcs,
        linux_src,
        windows_src,
        hub_name = hub_name,
        linux_pkg_config_modules = linux_pkg_config_modules,
        linux_has_target = linux_has_target,
        windows_has_target = windows_has_target,
    ))
    apple_libs_arg = plugin_apple_libs_arg(package_name, macos_srcs, ios_srcs)
    linux_libs_arg = plugin_desktop_libs_arg(package_name, linux_src, "linux", active = linux_has_target)
    windows_libs_arg = plugin_desktop_libs_arg(package_name, windows_src, "windows", active = windows_has_target)
    privacy_arg = plugin_privacy_files_arg(
        _apple_macos_privacy(apple),
        _apple_ios_privacy(apple),
        apple_macos_privacy_bundles = _apple_macos_privacy_bundles(apple),
        apple_ios_privacy_bundles = _apple_ios_privacy_bundles(apple),
    )
    pub_attrs = _format_scc_pub_attrs(assets)
    is_plugin = bool(
        platforms_json or apple_libs_arg or linux_libs_arg or
        windows_libs_arg or privacy_arg,
    )
    info_rule = "flutter_plugin" if is_plugin else "flutter_library"
    info_load = 'load("@rules_flutter//flutter:defs.bzl", "{rule}")'.format(rule = info_rule)
    merged_loads = _merge_load_blocks(dart_loads + [info_load] + extra_loads)

    platforms_arg = ""
    if platforms_json:
        platforms_arg = "    plugin_platforms_json = %s,\n" % starlark_string_literal(platforms_json)
    elif is_plugin:
        platforms_arg = "    platforms = [],\n"

    info_attrs = (
        platforms_arg + apple_libs_arg + linux_libs_arg +
        windows_libs_arg + privacy_arg + pub_attrs
    )

    return """{loads}

{dart_body}

{info_rule}(
    name = "_flutter_info",
    srcs = [],
    package_name = "{name}",
{member_info_attrs}    visibility = ["//visibility:public"],
)
{extra_targets}
exports_files(glob(["**/*"], exclude = ["BUILD*", "WORKSPACE*"]))
""".format(
        loads = merged_loads,
        dart_body = dart_body,
        info_rule = info_rule,
        name = package_name,
        member_info_attrs = info_attrs,
        extra_targets = _member_extra_targets(
            package_name,
            apple,
            desktop,
            defines,
            windows_linkopts,
            windows_unsupported,
            linux_pkg_config_modules,
            linux_unsupported,
            linux_outside_srcs = linux_outside_srcs,
            linux_outside_hdr_dirs = linux_outside_hdr_dirs,
            linux_outside_hdrs = linux_outside_hdrs,
            linux_extra_includes = linux_extra_includes,
            windows_outside_srcs = windows_outside_srcs,
            windows_outside_hdr_dirs = windows_outside_hdr_dirs,
            windows_outside_hdrs = windows_outside_hdrs,
            windows_extra_includes = windows_extra_includes,
        ),
    )

def _strip_overlay_info_srcs(tail):
    """Replaces `srcs = glob(...lib/...)` with `srcs = []` inside `_flutter_info`."""
    rule_end = tail.find("\n)\n")
    scope = tail[:rule_end] if rule_end >= 0 else tail
    rest = tail[rule_end:] if rule_end >= 0 else ""
    marker = "    srcs = glob("
    idx = scope.find(marker)
    if idx < 0:
        return tail
    close = scope.find("),\n", idx)
    if close < 0 or "lib/" not in scope[idx:close]:
        return tail
    return scope[:idx] + "    srcs = [],\n" + scope[close + len("),\n"):] + rest

def adapt_scc_member_overlay_content(package_name, language_version, version, plugin, overlay_content, suite_host = False):
    """Adapts a package's top-level `BUILD.bazel.tpl` overlay for an SCC member.

    Args:
        package_name: The member package name.
        language_version: Derived Dart language version.
        version: Package version string.
        plugin: Optional hook metadata struct.
        overlay_content: Substituted top-level overlay BUILD content.
        suite_host: As for `make_scc_member_build_content`; the same value as `flutter_test_package.bzl` was written with.

    Returns:
        Combined member BUILD.bazel content defining `<package_name>` as a
        `dart_package_member` and `_flutter_info` from the overlay's target.
    """
    dart_content = _render_dart_member_content(package_name, language_version, version, plugin, suite_host = suite_host)
    dart_loads, dart_body = _split_loads_and_body(dart_content)
    rewritten = overlay_content.replace(
        '"//:',
        '"//' + package_name + ":",
    )
    name_attr = '    name = "' + package_name + '",\n'
    head, sep, tail = rewritten.partition(name_attr)
    if sep:
        rewritten = head + '    name = "_flutter_info",\n' + _strip_overlay_info_srcs(tail)
    ov_loads, ov_body = _split_loads_and_body(rewritten)
    merged_loads = _merge_load_blocks(dart_loads + ov_loads)
    return (
        merged_loads + "\n\n" +
        dart_body + "\n\n" +
        ov_body + "\n\n" +
        'exports_files(glob(["**/*"], exclude = ["BUILD*", "WORKSPACE*"]))\n'
    )
