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
load(":swiftpm_binary.bzl", "swiftpm_own_binary_repo_name")
load(":swiftpm_binary_repo.bzl", "swiftpm_binary_inspect_xcframework")
load(":swiftpm_paths.bzl", "swiftpm_join_path", "swiftpm_normalize_relative_path")
load(":swiftpm_resources.bzl", "swiftpm_list_resource_files")

visibility(["//flutter/...", "//tests/..."])

_LOAD = "load(\"@rules_flutter//flutter/private:flutter_apple_plugin_resources.bzl\", \"flutter_apple_plugin_resources\")"
_XCFRAMEWORK_LOAD = "load(\"@rules_flutter//flutter:ios.bzl\", \"flutter_apple_xcframework_import\")"
_SAFE_NAME_CHARS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-"

def swiftpm_own_carrier(plugin, target):
    """The label of the target that hands one own bundle to the app.

    Args:
        plugin: The pub plugin name.
        target: The own target's name.

    Returns:
        The label, relative to the spoke.
    """
    return ":_{plugin}__own_{target}__apple_resources".format(plugin = plugin, target = target)

def _own_binary_target_name(plugin, target):
    """The spoke target name of a plugin's local `path:` binary target."""
    safe = "".join([c if c in _SAFE_NAME_CHARS else "_" for c in target.elems()])
    return "_{plugin}__own_bin_{safe}".format(plugin = plugin, safe = safe)

def _plan_own_binaries(ctx, plugin, own, root, binary_repos, version_check):
    """Resolve `own.binary_targets` into dep labels and local xcframework import BUILD blocks."""
    labels = {}
    errors = []
    blocks = []
    loads = []
    binary_targets = own.get("binary_targets", {})
    for name in sorted(binary_targets.keys()):
        entry = binary_targets[name]
        if "url" in entry:
            repo = binary_repos.get(name) or swiftpm_own_binary_repo_name(name, entry["checksum"])
            labels[name] = "@{repo}//:{target}".format(repo = repo, target = name)
            continue
        if "path" not in entry:
            continue
        rel = swiftpm_normalize_relative_path(entry["path"])
        if not rel.ok:
            errors.append("plugin {plugin}: binary target {name} path {path} is invalid ({err}).".format(
                plugin = repr(plugin),
                name = repr(name),
                path = repr(entry["path"]),
                err = rel.error,
            ))
            continue
        xcframework = swiftpm_join_path(root, rel.path)
        if not xcframework.endswith(".xcframework"):
            errors.append("plugin {plugin}: binary target {name} path {path} must name an `.xcframework` directory.".format(
                plugin = repr(plugin),
                name = repr(name),
                path = repr(entry["path"]),
            ))
            continue
        if not ctx.path(xcframework).exists:
            errors.append("plugin {plugin}: binary target {name} path {path} does not exist.".format(
                plugin = repr(plugin),
                name = repr(name),
                path = repr(xcframework),
            ))
            continue
        inspected = swiftpm_binary_inspect_xcframework(ctx, xcframework)
        if not inspected.ok:
            errors.append("plugin {plugin}: binary target {name} ({path}): {err}.".format(
                plugin = repr(plugin),
                name = repr(name),
                path = repr(xcframework),
                err = inspected.error,
            ))
            continue
        imp_name = _own_binary_target_name(plugin, name)
        fg_name = imp_name + ".xcframework"
        srcs_expr = "glob([{pattern}])".format(pattern = starlark_string_literal(xcframework + "/**"))
        if version_check:
            srcs_expr += " + [{check}]".format(check = starlark_string_literal(version_check))
        blocks.append("\n".join([
            "filegroup(",
            "    name = {name},".format(name = starlark_string_literal(fg_name)),
            "    srcs = {srcs},".format(srcs = srcs_expr),
            "    tags = [\"manual\"],",
            "    visibility = [\"//visibility:private\"],",
            ")",
            "",
            "flutter_apple_xcframework_import(",
            "    name = {name},".format(name = starlark_string_literal(imp_name)),
            "    framework = {fw},".format(fw = starlark_string_literal(":" + fg_name)),
            "    linkage = {linkage},".format(linkage = starlark_string_literal(inspected.linkage)),
            ")",
        ]))
        if _XCFRAMEWORK_LOAD not in loads:
            loads.append(_XCFRAMEWORK_LOAD)
        labels[name] = ":" + imp_name
    return struct(
        labels = labels,
        error = errors[0] if errors else "",
        blocks = blocks,
        loads = loads,
    )

def swiftpm_own_binary_plan(ctx, plugin):
    """Resolve `own.binary_targets` from `ctx.attr.swiftpm_own` without writing any files.

    Args:
        ctx: The spoke's repository context.
        plugin: The pub plugin name.

    Returns:
        `struct(binary_labels, binary_error)` mapping binary target names to Bazel import labels.
    """
    raw = getattr(ctx.attr, "swiftpm_own", "")
    if not raw:
        return struct(binary_labels = {}, binary_error = "")
    spec = json.decode(raw)
    root = swiftpm_normalize_relative_path(spec["root"]).path
    own = spec.get("own", {})
    planned = _plan_own_binaries(ctx, plugin, own, root, spec.get("binary_repos", {}), spec.get("version_check", ""))
    return struct(binary_labels = planned.labels, binary_error = planned.error)

def swiftpm_own_plan(ctx, plugin):
    """What the spoke adds for the plugin's `own` entry, or None when it has none.

    Args:
        ctx: The spoke's repository context (the plugin extracted, `swiftpm_own` set or not).
        plugin: The pub plugin name.

    Returns:
        None, or `struct(text, loads, carriers, owned, accessors, binary_labels, binary_error)`:
        the BUILD text to append, the `load` lines it needs, the label of each carrier target, the
        plugin-relative paths of the files the bundles hold, a `struct(label, header)` per own Clang
        target with resources, `binary_labels` mapping `own.binary_targets` names to their Bazel
        import labels, and `binary_error` when a local binary target could not be read.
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
        if "path" in target or target.get("resources"):
            target["path"] = swiftpm_join_path(root, target.get("path", ""))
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
    version_check = spec.get("version_check", "")
    checks_line = (
        ["    checks = [{check}],".format(check = starlark_string_literal(version_check))] if version_check else []
    )
    carriers = []
    blocks = []
    for name in sorted(built.bundles.keys()):
        carriers.append(swiftpm_own_carrier(plugin, name))
        blocks.append("\n".join([
            "flutter_apple_plugin_resources(",
            "    name = {name},".format(name = starlark_string_literal(carriers[-1][1:])),
            "    lib = {lib},".format(lib = starlark_string_literal(":" + name + "_bundle")),
        ] + checks_line + [
            "    tags = [\"manual\"],",
            "    target_compatible_with = [\"@platforms//os:ios\"],",
            "    visibility = [\"//visibility:private\"],",
            ")",
        ]))
    binaries = _plan_own_binaries(ctx, plugin, own, root, spec.get("binary_repos", {}), version_check)
    if not carriers and not binaries.labels and not binaries.error:
        return None
    for path in sorted(built.files.keys()):
        ctx.file(path, built.files[path])
    lines = built.text.split("\n")
    loads = [line for line in lines if line.startswith("load(")]
    if carriers:
        loads.append(_LOAD)
    for line in binaries.loads:
        if line not in loads:
            loads.append(line)
    parts = []
    body = "\n".join([line for line in lines if not line.startswith("load(")]).strip("\n")
    if body:
        parts.append(body)
    parts.extend(blocks)
    parts.extend(binaries.blocks)
    text = "\n\n".join(parts) + "\n" if parts else ""
    return struct(
        loads = loads,
        text = text,
        carriers = carriers,
        owned = sorted(owned.keys()),
        accessors = [built.accessors[name] for name in sorted(built.accessors.keys())],
        binary_labels = binaries.labels,
        binary_error = binaries.error,
    )

def swiftpm_own_content(content, plugin, plan):
    """Adds the own bundles and local binary target imports to a plugin spoke's BUILD content.

    Args:
        content: The rendered spoke BUILD content.
        plugin: The pub plugin name.
        plan: What `swiftpm_own_plan` returned (not None).

    Returns:
        The content with the bundles' and binary imports' targets and the carriers in `ios_libs`.
    """
    if plan.carriers:
        marker = 'flutter_plugin(\n    name = "{name}",\n'.format(name = plugin)
        head, sep, tail = content.partition(marker)
        if not sep:
            fail("flutter.pub plugin {plugin}: the spoke has no `flutter_plugin` to take the resource bundles of its own SwiftPM targets.".format(plugin = repr(plugin)))
        resources = ":_{plugin}_apple_ios__apple_resources".format(plugin = plugin)
        ios_branch = '        "@platforms//os:ios": [{label}],\n'.format(label = starlark_string_literal(resources))
        model_ios_branch = '        "@rules_flutter//flutter/private/settings:plugins_from_model_ios_on": [{label}],\n'.format(label = starlark_string_literal(resources))
        labels = ", ".join([starlark_string_literal(c) for c in plan.carriers])
        if ios_branch in tail:
            # The plugin links model packages or binary targets: `ios_libs` holds their resources/imports, and own bundles join them.
            tail = tail.replace(ios_branch, '        "@platforms//os:ios": [{label}, {labels}],\n'.format(label = starlark_string_literal(resources), labels = labels), 1)
            if model_ios_branch in tail:
                tail = tail.replace(model_ios_branch, '        "@rules_flutter//flutter/private/settings:plugins_from_model_ios_on": [{label}, {labels}],\n'.format(label = starlark_string_literal(resources), labels = labels), 1)
        else:
            tail = '    ios_libs = select({{\n        "@platforms//os:ios": [{labels}],\n        "//conditions:default": [],\n    }}),\n'.format(labels = labels) + tail
        content = head + sep + tail
    missing_loads = [line for line in plan.loads if line not in content]
    loads = "\n".join(missing_loads) + "\n" if missing_loads else ""
    if plan.text:
        content = loads + content + "\n" + plan.text
    elif loads:
        content = loads + content
    return _with_accessors(content, plugin, plan.accessors)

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

def _with_accessors(content, plugin, accessors):
    """Gives the plugin's iOS library the accessors of its own Clang targets, as stock compiles them.

    The library depends on each accessor library and compiles with `-include` of each header, found through
    the accessor library's include directory. A spoke without an iOS library of the plugin is not changed:
    nothing compiles the plugin's code there.

    Args:
        content: The spoke BUILD content.
        plugin: The pub plugin name.
        accessors: What `swiftpm_own_plan` returned in `accessors`.

    Returns:
        The content with the accessors in the plugin's `<plugin>_apple_ios` library.
    """
    if not accessors:
        return content
    marker = '    name = "{name}_apple_ios",\n'.format(name = plugin)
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
