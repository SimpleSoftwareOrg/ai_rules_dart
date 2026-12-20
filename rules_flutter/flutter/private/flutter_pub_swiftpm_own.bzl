"""A plugin spoke's own SwiftPM resource bundles (schema 2, `plugins.<name>.own`; #282).

A plugin whose `swiftpm_model.json` entry has `own` gets, in its spoke, the `<Package>_<Target>.bundle` of
each own target with resources (built by `swiftpm_model_own_build`, so one bundle naming and one privacy
manifest path with the packages). A `flutter_apple_plugin_resources` target per bundle hands it to the app
through the plugin's `ios_libs`. The plugin's code stays on the Apple (pods) model, and the privacy manifests
the bundles hold leave its loose `apple_privacy_files`, so no manifest is in the app twice.

An own Clang target with resources also gets the `SWIFTPM_MODULE_BUNDLE` accessor stock SwiftPM writes, and the
plugin's iOS library compiles with `-include` of its header, as stock compiles the target's sources: the header
imports Foundation, which a plugin's private header may rely on (`sqflite_darwin`'s `SqfliteCursor.h`, #892).
"""

load(":flutter_pub_apple_swiftpm.bzl", "swiftpm_model_own_build")
load(":starlark_literal.bzl", "starlark_string_literal")
load(":swiftpm_paths.bzl", "swiftpm_join_path", "swiftpm_normalize_relative_path")
load(":swiftpm_resources.bzl", "swiftpm_list_resource_files")

visibility(["//flutter/...", "//tests/..."])

_LOAD = "load(\"@rules_flutter//flutter/private:flutter_apple_plugin_resources.bzl\", \"flutter_apple_plugin_resources\")"

def swiftpm_own_carrier(plugin, target, platform = "ios"):
    """The label of the target that hands one own bundle to the app.

    Args:
        plugin: The pub plugin name.
        target: The own target's name.
        platform: `"ios"` or `"macos"`.

    Returns:
        The label, relative to the spoke.
    """
    suffix = "_macos" if platform == "macos" else ""
    return ":_{plugin}__own_{target}{suffix}__apple_resources".format(plugin = plugin, target = target, suffix = suffix)

def swiftpm_own_plan(ctx, plugin, platform = "ios"):
    """What the spoke adds for the plugin's `own` entry, or None when it has none.

    Args:
        ctx: The spoke's repository context (the plugin extracted, `swiftpm_own` / `swiftpm_own_macos` set or not).
        plugin: The pub plugin name.
        platform: `"ios"` (reads `swiftpm_own`) or `"macos"` (reads `swiftpm_own_macos`).

    Returns:
        None, or `struct(text, loads, carriers, owned, accessors, platform)`: the BUILD text to append, the `load` lines it
        needs, the label of each carrier target, the plugin-relative paths of the files the bundles hold, a
        `struct(label, header)` per own Clang target with resources, and `platform`.
        The accessors' and resource infoplist files are written into the spoke.
    """
    attr_name = "swiftpm_own_macos" if platform == "macos" else "swiftpm_own"
    raw = getattr(ctx.attr, attr_name, "")
    if not raw:
        return None
    target_suffix = "_macos" if platform == "macos" else ""
    spec = json.decode(raw)
    root = swiftpm_normalize_relative_path(spec["root"]).path
    own = dict(spec["own"])

    # The model's target paths are relative to the plugin's SwiftPM directory; the spoke's BUILD is at the plugin's root.
    targets = {}
    listed = {}
    owned = {}
    for name, target in own["targets"].items():
        target = dict(target)
        if "path" in target or target.get("resources"):
            target["path"] = swiftpm_join_path(root, target.get("path", ""))
        targets[name] = target
        if target.get("resources"):
            listed[name] = swiftpm_list_resource_files(ctx, target["path"], target)
            for files in listed[name].values():
                for file in files:
                    owned[swiftpm_join_path(target["path"], file)] = True
    own["targets"] = targets
    built = swiftpm_model_own_build(plugin, own, listed, target_suffix = target_suffix, platform = platform)
    if not built.ok:
        fail("flutter.pub plugin {plugin}: {error}.".format(plugin = repr(plugin), error = built.error))
    version_check = spec.get("version_check", "")
    checks_line = (
        ["    checks = [{check}],".format(check = starlark_string_literal(version_check))] if version_check else []
    )
    carriers = []
    blocks = []
    for name in sorted(built.bundles.keys()):
        carriers.append(swiftpm_own_carrier(plugin, name, platform = platform))
        blocks.append("\n".join([
            "flutter_apple_plugin_resources(",
            "    name = {name},".format(name = starlark_string_literal(carriers[-1][1:])),
            "    lib = {lib},".format(lib = starlark_string_literal(":" + name + target_suffix + "_bundle")),
        ] + checks_line + [
            "    tags = [\"manual\"],",
            "    target_compatible_with = [\"@platforms//os:{platform}\"],".format(platform = platform),
            "    visibility = [\"//visibility:private\"],",
            ")",
        ]))
    if not carriers:
        return None
    for path in sorted(built.files.keys()):
        ctx.file(path, built.files[path])
    lines = built.text.split("\n")
    loads = [line for line in lines if line.startswith("load(")]
    loads.append(_LOAD)
    text = "\n".join([line for line in lines if not line.startswith("load(")]).strip("\n")
    return struct(
        loads = loads,
        text = text + "\n\n" + "\n\n".join(blocks) + "\n",
        carriers = carriers,
        owned = sorted(owned.keys()),
        accessors = [built.accessors[name] for name in sorted(built.accessors.keys())],
        platform = platform,
    )

def swiftpm_own_content(content, plugin, plan):
    """Adds the own bundles to a plugin spoke's BUILD content.

    Args:
        content: The rendered spoke BUILD content.
        plugin: The pub plugin name.
        plan: What `swiftpm_own_plan` returned (not None).

    Returns:
        The content with the bundles' targets and the carriers in the plugin's `<platform>_libs`.
    """
    platform = getattr(plan, "platform", "ios")
    libs_attr = "macos_libs" if platform == "macos" else "ios_libs"
    marker = 'flutter_plugin(\n    name = "{name}",\n'.format(name = plugin)
    head, sep, tail = content.partition(marker)
    if not sep:
        fail("flutter.pub plugin {plugin}: the spoke has no `flutter_plugin` to take the resource bundles of its own SwiftPM targets.".format(plugin = repr(plugin)))
    resources = ":_{plugin}_apple_{platform}__apple_resources".format(plugin = plugin, platform = platform)
    branch = '        "@platforms//os:{platform}": [{label}],\n'.format(platform = platform, label = starlark_string_literal(resources))
    labels = ", ".join([starlark_string_literal(c) for c in plan.carriers])
    if branch in tail:
        # The plugin links model packages: its `<platform>_libs` holds their resources, and the own bundles join them.
        tail = tail.replace(branch, '        "@platforms//os:{platform}": [{label}, {labels}],\n'.format(platform = platform, label = starlark_string_literal(resources), labels = labels), 1)
    else:
        tail = '    {libs_attr} = select({{\n        "@platforms//os:{platform}": [{labels}],\n        "//conditions:default": [],\n    }}),\n'.format(libs_attr = libs_attr, platform = platform, labels = labels) + tail
    new_loads = [line for line in plan.loads if line not in head]
    loads = "\n".join(new_loads) + "\n" if new_loads else ""
    content = loads + head + sep + tail + "\n" + plan.text
    return _with_accessors(content, plugin, plan.accessors, platform = platform)

def _prepend_objc_copts(block, flags):
    """Prepend `flags` onto `objc_copts` in `block`, or add the attribute when absent.

    Args:
        block: The `<plugin>_apple_ios` attribute text (between `name = ...,\\n` and `\\n)`).
        flags: The `-include` compiler flags to prepend.

    Returns:
        The attribute text with a single `objc_copts` attribute.
    """
    attr_prefix = "    objc_copts = "
    if block.startswith(attr_prefix):
        start = 0
    else:
        idx = block.find("\n" + attr_prefix)
        start = idx + 1 if idx >= 0 else -1
    if start < 0:
        return "    objc_copts = {flags},\n".format(flags = starlark_string_literal(flags)) + block
    rhs_start = start + len(attr_prefix)
    rhs = block[rhs_start:]
    if rhs.startswith("[\n"):
        items = "".join(["        {flag},\n".format(flag = starlark_string_literal(f)) for f in flags])
        return block[:rhs_start + 2] + items + rhs[2:]
    if rhs.startswith("[]"):
        return block[:rhs_start] + starlark_string_literal(flags) + rhs[2:]
    if rhs.startswith("["):
        prefix = ", ".join([starlark_string_literal(f) for f in flags]) + ", "
        return block[:rhs_start + 1] + prefix + rhs[1:]
    if rhs.startswith("select("):
        items = "".join(["        {flag},\n".format(flag = starlark_string_literal(f)) for f in flags])
        return block[:rhs_start] + "[\n" + items + "    ] +\n    " + rhs
    return block[:rhs_start] + starlark_string_literal(flags) + " + " + rhs

def _with_accessors(content, plugin, accessors, platform = "ios"):
    """Gives the plugin's Apple library the accessors of its own Clang targets, as stock compiles them.

    The library depends on each accessor library and compiles with `-include` of each header, found through
    the accessor library's include directory. A spoke without a library for `platform` is not changed:
    nothing compiles the plugin's code there.

    Args:
        content: The spoke BUILD content.
        plugin: The pub plugin name.
        accessors: What `swiftpm_own_plan` returned in `accessors`.
        platform: `"ios"` or `"macos"`.

    Returns:
        The content with the accessors in the plugin's `<plugin>_apple_<platform>` library.
    """
    if not accessors:
        return content
    marker = '    name = "{name}_apple_{platform}",\n'.format(name = plugin, platform = platform)
    head, sep, tail = content.partition(marker)
    if not sep:
        return content
    block, end, rest = tail.partition("\n)")
    labels = "".join(["        {label},\n".format(label = starlark_string_literal(a.label)) for a in accessors])
    if "    deps = [\n" in block:
        # The plugin links model packages: the accessors join them.
        block = block.replace("    deps = [\n", "    deps = [\n" + labels, 1)
    else:
        block = "    deps = [\n" + labels + "    ],\n" + block
    flags = []
    for a in accessors:
        flags += ["-include", a.header]
    block = _prepend_objc_copts(block, flags)
    return head + sep + block + end + rest
