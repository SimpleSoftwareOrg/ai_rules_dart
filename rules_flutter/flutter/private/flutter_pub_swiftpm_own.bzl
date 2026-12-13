"""A plugin spoke's own SwiftPM resource bundles (schema 2, `plugins.<name>.own`; #282).

A plugin whose `swiftpm_model.json` entry has `own` gets, in its spoke, the `<Package>_<Target>.bundle` of
each own target with resources (built by `swiftpm_model_own_build`, so one bundle naming and one privacy
manifest path with the packages). A `flutter_apple_plugin_resources` target per bundle hands it to the app
through the plugin's `ios_libs`. The plugin's code stays on the Apple (pods) model, and the privacy manifests
the bundles hold leave its loose `apple_privacy_files`, so no manifest is in the app twice.
"""

load(":flutter_pub_apple_swiftpm.bzl", "swiftpm_model_own_build")
load(":starlark_literal.bzl", "starlark_string_literal")
load(":swiftpm_paths.bzl", "swiftpm_join_path", "swiftpm_normalize_relative_path")
load(":swiftpm_resources.bzl", "swiftpm_list_resource_files")

visibility(["//flutter/...", "//tests/..."])

_LOAD = "load(\"@rules_flutter//flutter/private:flutter_apple_plugin_resources.bzl\", \"flutter_apple_plugin_resources\")"

def swiftpm_own_carrier(plugin, target):
    """The label of the target that hands one own bundle to the app.

    Args:
        plugin: The pub plugin name.
        target: The own target's name.

    Returns:
        The label, relative to the spoke.
    """
    return ":_{plugin}__own_{target}__apple_resources".format(plugin = plugin, target = target)

def swiftpm_own_plan(ctx, plugin):
    """What the spoke adds for the plugin's `own` entry, or None when it has none.

    Args:
        ctx: The spoke's repository context (the plugin extracted, `swiftpm_own` set or not).
        plugin: The pub plugin name.

    Returns:
        None, or `struct(text, loads, carriers, owned)`: the BUILD text to append, the `load` lines it needs, the
        label of each carrier target and the plugin-relative paths of the files the bundles hold.
    """
    raw = getattr(ctx.attr, "swiftpm_own", "")
    if not raw:
        return None
    spec = json.decode(raw)
    root = swiftpm_normalize_relative_path(spec["root"]).path
    own = dict(spec["own"])

    # The model's target paths are relative to the plugin's SwiftPM directory; the spoke's BUILD is at the plugin's root.
    targets = {}
    listed = {}
    owned = {}
    for name, target in own["targets"].items():
        target = dict(target)
        target["path"] = swiftpm_join_path(root, target["path"])
        targets[name] = target
        if target.get("resources"):
            listed[name] = swiftpm_list_resource_files(ctx, target["path"], target)
            for files in listed[name].values():
                for file in files:
                    owned[swiftpm_join_path(target["path"], file)] = True
    own["targets"] = targets
    built = swiftpm_model_own_build(plugin, own, listed)
    if not built.ok:
        fail("flutter.pub plugin {plugin}: {error}.".format(plugin = repr(plugin), error = built.error))
    carriers = []
    blocks = []
    for name in sorted(built.bundles.keys()):
        carriers.append(swiftpm_own_carrier(plugin, name))
        blocks.append("flutter_apple_plugin_resources(\n    name = {name},\n    lib = {lib},\n    tags = [\"manual\"],\n    target_compatible_with = [\"@platforms//os:ios\"],\n    visibility = [\"//visibility:private\"],\n)".format(
            name = starlark_string_literal(carriers[-1][1:]),
            lib = starlark_string_literal(":" + name + "_bundle"),
        ))
    if not carriers:
        return None
    lines = built.text.split("\n")
    loads = [line for line in lines if line.startswith("load(")]
    loads.append(_LOAD)
    text = "\n".join([line for line in lines if not line.startswith("load(")]).strip("\n")
    return struct(
        loads = loads,
        text = text + "\n\n" + "\n\n".join(blocks) + "\n",
        carriers = carriers,
        owned = sorted(owned.keys()),
    )

def swiftpm_own_content(content, plugin, plan):
    """Adds the own bundles to a plugin spoke's BUILD content.

    Args:
        content: The rendered spoke BUILD content.
        plugin: The pub plugin name.
        plan: What `swiftpm_own_plan` returned (not None).

    Returns:
        The content with the bundles' targets and the carriers in the plugin's `ios_libs`.
    """
    marker = 'flutter_plugin(\n    name = "{name}",\n'.format(name = plugin)
    head, sep, tail = content.partition(marker)
    if not sep:
        fail("flutter.pub plugin {plugin}: the spoke has no `flutter_plugin` to take the resource bundles of its own SwiftPM targets.".format(plugin = repr(plugin)))
    resources = ":_{plugin}_apple_ios__apple_resources".format(plugin = plugin)
    branch = '        "@platforms//os:ios": [{label}],\n'.format(label = starlark_string_literal(resources))
    labels = ", ".join([starlark_string_literal(c) for c in plan.carriers])
    if branch in tail:
        # The plugin links model packages: its `ios_libs` holds their resources, and the own bundles join them.
        tail = tail.replace(branch, '        "@platforms//os:ios": [{label}, {labels}],\n'.format(label = starlark_string_literal(resources), labels = labels), 1)
    else:
        tail = '    ios_libs = select({{\n        "@platforms//os:ios": [{labels}],\n        "//conditions:default": [],\n    }}),\n'.format(labels = labels) + tail
    loads = "\n".join(plan.loads) + "\n" if plan.loads else ""
    return loads + head + sep + tail + "\n" + plan.text
