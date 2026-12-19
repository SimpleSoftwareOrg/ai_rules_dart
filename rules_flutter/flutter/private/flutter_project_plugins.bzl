"""Plugin metadata JSON for Gazelle, reusing the hub generator's detection."""

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/pub/internal:project.bzl", "projects_facts")
load(":flutter_pub_apple.bzl", "detect_apple_plugin_sources")
load(":flutter_pub_desktop.bzl", "detect_desktop_plugin_sources")
load(":flutter_pubspec.bzl", "parse_flutter_plugin_block", "plugin_platforms_json")

visibility(["//flutter/..."])

_PLUGIN_PLATFORM_DIRS = ("ios", "macos", "darwin", "linux", "windows")

def _project_context(rctx, project_dir):
    base = str(project_dir)

    def _path(rel):
        return rctx.path(base + "/" + rel if rel else base)

    def _read(rel):
        return rctx.read(_path(rel))

    return struct(path = _path, read = _read)

def _watch_plugin_dirs(rctx, project_dir):
    for d in _PLUGIN_PLATFORM_DIRS:
        sub = project_dir.get_child(d)
        if sub.exists and sub.is_dir:
            rctx.watch_tree(sub)
        else:
            rctx.watch(sub)

def _flutter_project_plugins_impl(rctx):
    found = projects_facts(rctx, rctx.attr.projects)
    plugins = {}
    for p in sorted(found):
        info = found[p]
        if info.spec == None:
            continue
        plugin_block = parse_flutter_plugin_block(info.spec)
        if not plugin_block.present:
            continue
        _watch_plugin_dirs(rctx, info.dir)
        pkg_name = info.facts.name
        if not pkg_name:
            continue
        pkg_ctx = _project_context(rctx, info.dir)
        apple = detect_apple_plugin_sources(pkg_ctx, pkg_name, plugin_block)
        desktop = detect_desktop_plugin_sources(pkg_ctx, pkg_name, plugin_block)
        plugins[p] = {
            "package_name": pkg_name,
            "plugin_platforms_json": plugin_platforms_json(plugin_block),
            "apple_macos_srcs": apple.macos_srcs,
            "apple_macos_includes": apple.macos_includes,
            "apple_macos_manifests": apple.macos_manifests,
            "apple_ios_srcs": apple.ios_srcs,
            "apple_ios_includes": apple.ios_includes,
            "apple_ios_manifests": apple.ios_manifests,
            "linux_src_dir": desktop.linux,
            "windows_src_dir": desktop.windows,
        }
    rctx.file("plugins.json", json.encode({"version": 1, "plugins": plugins}))
    rctx.file("BUILD.bazel", 'exports_files(["plugins.json"], visibility = ["//visibility:public"])\n')

flutter_project_plugins = repository_rule(
    implementation = _flutter_project_plugins_impl,
    doc = "Generates `plugins.json` describing in-repo `flutter: plugin:` packages for Gazelle.",
    attrs = {
        "projects": attr.string_list(
            doc = "Project directories relative to the main repository root.",
        ),
    },
)
