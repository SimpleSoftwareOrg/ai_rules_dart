"""Settings translation and BUILD rendering for plugin-local SwiftPM targets.

The detection half of `flutter_pub_apple_local.bzl` walks a plugin manifest and
selects each reached target's files; this half turns one selected target into a
`flutter_apple_plugin_library` or `flutter_apple_plugin_objc_library` call. It
keeps the manifest's C-family settings target-local: a `cSettings` `.define`
lands in `copts`, a `cxxSettings` `.define` in `cxxopts`, and a `.headerSearchPath`
on a helper reached through `implementation_deps`. It also splices the rendered
local targets, and the settings of the primary target itself, into the
primary spoke BUILD file.
"""

load(":starlark_literal.bzl", "decode_starlark_escapes", "starlark_string_literal")
load(":swiftpm_settings.bzl", "swiftpm_render_list_attr", "swiftpm_target_setting_entries")
load(":swiftpm_translate.bzl", "swiftpm_c99name", "swiftpm_is_model_label")

visibility(["//flutter/..."])

def local_missing_dir_error(plugin, target_name, target_dir):
    """The refusal naming a target whose directory does not exist.

    Args:
        plugin: The pub plugin name.
        target_name: The manifest target name.
        target_dir: The directory that is missing on disk.

    Returns:
        The failure string, naming all three verbatim.
    """
    msg = "Flutter plugin %r: local target %r directory %r does not exist."
    return msg % (plugin, target_name, target_dir)

def local_library_name(plugin, platform, target_name):
    """The emitted Bazel library target name of one plugin-local target.

    Args:
        plugin: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        target_name: The manifest target name.

    Returns:
        The target name, formatted as `<plugin>_apple_<platform>__<c99name>`.
    """
    return "%s_apple_%s__%s" % (plugin, platform, swiftpm_c99name(target_name))

def apple_local_normalize_path(target_dir, name):
    """Resolve one `.headerSearchPath` against the target directory.

    Args:
        target_dir: The package-relative target directory.
        name: The manifest's search path.

    Returns:
        `struct(ok, path)`: `path` is package-relative when `ok`.
    """
    out = []
    for s in (target_dir + "/" + name).split("/"):
        if s and s != ".":
            if s == "..":
                if not out:
                    return struct(ok = False, path = "")
                out.pop()
            else:
                out.append(s)
    return struct(ok = True, path = "/".join(out))

def apple_local_setting_entry(setting, target_dir):
    """Translate one C-family setting, folding a sibling search path.

    Args:
        setting: The parsed setting struct.
        target_dir: The package-relative target directory.

    Returns:
        `struct(ok, error, text, private_include, platforms)`.
    """
    cond = getattr(setting, "condition", None)
    plat = getattr(cond, "platforms", None) if cond else None
    if getattr(setting, "kind", "") == "headerSearchPath":
        p = apple_local_normalize_path(target_dir, setting.name)
        if not p.ok:
            return struct(
                ok = False,
                error = "headerSearchPath(%r) escapes the repository" % setting.name,
                text = "",
                private_include = False,
                platforms = None,
            )
        return struct(
            ok = True,
            error = "",
            text = p.path,
            private_include = True,
            platforms = plat,
        )
    val = getattr(setting, "value", "")
    def_val = ("=" + val) if val else ""
    return struct(
        ok = True,
        error = "",
        text = "-D" + setting.name + def_val,
        private_include = False,
        platforms = plat,
    )

def apple_local_setting_entries(settings, target_dir):
    """Translate a C-family setting list, allowing a sibling search path.

    Args:
        settings: The parsed `cSettings` or `cxxSettings` list.
        target_dir: The package-relative target directory.

    Returns:
        `struct(ok, error, flags, private_includes)`.
    """
    flags = []
    p_inc = []
    for s in settings:
        e = apple_local_setting_entry(s, target_dir)
        if not e.ok:
            return struct(ok = False, error = e.error, flags = [], private_includes = [])
        bucket = p_inc if e.private_include else flags
        bucket.append(struct(text = e.text, platforms = e.platforms))
    return struct(ok = True, error = "", flags = flags, private_includes = p_inc)

def apple_local_linkopts(settings):
    """Translate one target's `linkerSettings` list.

    Args:
        settings: The parsed `linkerSettings` list.

    Returns:
        The `struct(text, platforms)` link option entries.
    """
    linkopts = []
    for s in settings:
        cond = getattr(s, "condition", None)
        plat = getattr(cond, "platforms", None) if cond else None
        pfx = "-framework" if getattr(s, "kind", "") == "linkedFramework" else "-l"
        for v in ([pfx, s.name] if pfx == "-framework" else [pfx + s.name]):
            linkopts.append(struct(text = v, platforms = plat))
    return linkopts

def apple_local_clang_settings(target, target_dir):
    """Translate a C-family local target whose search path leaves its dir.

    Args:
        target: The parsed target struct.
        target_dir: The package-relative target directory.

    Returns:
        `struct(ok, detail, c_only, cxx, copts, linkopts, private_includes)`.
    """
    c_fold = apple_local_setting_entries(getattr(target, "c_settings", []), target_dir)
    cxx_fold = apple_local_setting_entries(getattr(target, "cxx_settings", []), target_dir)
    if not c_fold.ok or not cxx_fold.ok:
        err = c_fold.error if not c_fold.ok else cxx_fold.error
        return struct(
            ok = False,
            detail = err,
            c_only = [],
            cxx = [],
            copts = [],
            linkopts = [],
            private_includes = [],
        )
    return struct(
        ok = True,
        detail = "",
        c_only = c_fold.flags,
        cxx = cxx_fold.flags,
        copts = [],
        linkopts = apple_local_linkopts(getattr(target, "linker_settings", [])),
        private_includes = c_fold.private_includes + cxx_fold.private_includes,
    )

_SWIFT_ESCAPES = {"\\": "\\", "\"": "\"", "'": "'"}

def _swift_string_value(text):
    """The value a Swift string literal's body spells: `\\"` is `"`, `\\\\` is `\\`.

    The manifest reader keeps a `.define(..., to:)` value as written between the quotes. An
    `objc_library` tokenizes its `copts` like a Bourne shell, which undoes these escapes too, so
    C-family flags keep the text; a `swift_library` passes its `copts` as they are, so a flag for
    the Clang importer needs the value itself.
    """
    out = []
    escaped = False
    for c in text.elems():
        if escaped:
            out.append(_SWIFT_ESCAPES.get(c, "\\" + c))
            escaped = False
        elif c == "\\":
            escaped = True
        else:
            out.append(c)
    if escaped:
        out.append("\\")
    return "".join(out)

def _with_fields(original, **changes):
    """A copy of a struct with some fields replaced or added."""
    fields = {name: getattr(original, name) for name in dir(original) if name not in ("to_json", "to_proto")}
    fields.update(changes)
    return struct(**fields)

def _swift_view_setting(setting):
    """One C-family setting of a Swift target, adapted as `_swift_view` says."""
    if getattr(setting, "kind", "") == "headerSearchPath":
        return _with_fields(setting, within_package = True)
    if getattr(setting, "kind", "") == "define" and getattr(setting, "value", ""):
        return _with_fields(setting, value = _swift_string_value(setting.value))
    return setting

def _swift_view(target):
    """A Swift target as the shared translator should see its C-family settings.

    A `.define` value becomes the value the Swift literal spells (see `_swift_string_value`), and a
    `.headerSearchPath` may leave the target directory as long as it stays in the plugin's
    repository, as for a plugin's C-family targets.

    Args:
        target: The parsed target struct.

    Returns:
        The target struct with its `c_settings` and `cxx_settings` adapted.
    """
    return _with_fields(
        target,
        c_settings = [_swift_view_setting(s) for s in getattr(target, "c_settings", [])],
        cxx_settings = [_swift_view_setting(s) for s in getattr(target, "cxx_settings", [])],
    )

def apple_local_target_settings(target, target_dir, kind):
    """Translate one local target's settings, reusing the shared translator.

    A Swift target's `cSettings`/`cxxSettings` reach its Clang importer as SwiftPM passes them:
    a `.define` as `-Xcc -D...` in `copts`, a `.headerSearchPath` as a `private_includes` entry
    (`flutter_apple_plugin_library(private_includes = ...)`, a search path of that compile only).

    Args:
        target: The parsed target struct.
        target_dir: The package-relative target directory.
        kind: `"swift"` or `"clang"`.

    Returns:
        The shared translator's settings struct.
    """
    if kind == "swift":
        return swiftpm_target_setting_entries(_swift_view(target), target_dir, kind)
    translated = swiftpm_target_setting_entries(target, target_dir, kind)
    if translated.ok or "escapes the target directory" not in translated.detail:
        return translated
    return apple_local_clang_settings(target, target_dir)

def local_settings_bundle(target, target_dir):
    """Translate both views of one local target's settings.

    Args:
        target: The parsed target struct.
        target_dir: The package-relative target directory.

    Returns:
        `struct(settings, clang_settings, swift_settings)`.
    """
    swift = apple_local_target_settings(target, target_dir, "swift")
    clang = apple_local_target_settings(target, target_dir, "clang")
    selected = clang
    c_settings = getattr(target, "c_settings", []) + getattr(target, "cxx_settings", [])
    if (not clang.ok and swift.ok) or (swift.ok and getattr(target, "swift_settings", []) and not c_settings):
        selected = swift
    return struct(settings = selected, clang_settings = clang, swift_settings = swift)

def primary_settings_attrs(plugin, target, target_dir, swift):
    """Translate the primary target's own settings into attributes of the plugin's library.

    SwiftPM gives a C-family target's `cSettings` and `cxxSettings` to every C-family compile of
    the target (`.c`, `.m` and `.mm` alike, checked with `swift build -v` on both build systems):
    a `.define` becomes `-D...` and a `.headerSearchPath` `-I<target dir>/<path>`. They become the
    library's `objc_copts` and `private_includes`. A Swift target's become `-Xcc -D...` in `copts`
    and `private_includes`, with its `swiftSettings`, as for a sibling Swift target.
    Its `linkerSettings` are not translated here; the podspec's link settings still are.

    Args:
        plugin: The pub plugin name, for messages.
        target: The parsed primary target struct.
        target_dir: Its package-relative directory.
        swift: Whether the target's sources are Swift.

    Returns:
        `struct(ok, error, attrs)`: `attrs` holds `(attribute, entries)` pairs, entries
        `struct(text, platforms)`, only the non-empty ones.
    """
    settings = apple_local_target_settings(target, target_dir, "swift" if swift else "clang")
    if not settings.ok:
        return struct(ok = False, error = "Flutter plugin %r: %s." % (plugin, settings.detail), attrs = [])
    if swift:
        attrs = [("copts", settings.copts), ("private_includes", settings.private_includes)]
    else:
        attrs = [("objc_copts", settings.c_only + settings.cxx), ("private_includes", settings.private_includes)]
    return struct(ok = True, error = "", attrs = [(attr, entries) for attr, entries in attrs if entries])

def _render_src_list(name, paths):
    """Render one `name = [...]` source attribute.

    Args:
        name: The rule attribute the rendered list is assigned to, such as `srcs` or `hdrs`.
        paths: The repo-relative file paths.

    Returns:
        The attribute text, empty when there is no path.
    """
    if not paths:
        return ""
    items = ["        %s," % starlark_string_literal(p) for p in paths]
    return "    %s = [\n%s\n    ]," % (name, "\n".join(items))

def _local_deps(target, product_labels):
    """The dependency entries of one local target: its siblings and the plugin's SwiftPM products.

    A sibling target of a plugin's manifest (`firebase_core_objc` of `firebase_core`) links products of
    its own, which the reader resolves only for the primary target. A sibling gets the primary's
    products: a superset of what it links, which is harmless (a product of a package builds no more
    than it is reached by) and keeps its `@import`s and `#import <Package/Header.h>` resolvable.
    Only the labels of a `swiftpm_model.json` package are added: a pinned `swift_package_*` label
    renders as it did before the model existed, so an app without a model gets the same BUILD text.

    Args:
        target: The local target struct from `plugin_local_targets`.
        product_labels: The SwiftPM product labels the primary target links.

    Returns:
        The `struct(text, platforms)` entries.
    """
    return target.edges + [struct(text = label, platforms = None) for label in product_labels if swiftpm_is_model_label(label)]

def _render_plugin_defines(plugin_defines):
    """Render the `plugin_defines = [...]` attribute, or "" when it is empty.

    Args:
        plugin_defines: The `NAME` / `NAME=VALUE` entries for the target.

    Returns:
        The one-line attribute text, or "" when there is no entry.
    """
    if not plugin_defines:
        return ""
    items = ", ".join([starlark_string_literal(entry) for entry in plugin_defines])
    return "    plugin_defines = [%s]," % items

def _render_swift_local(plugin, platform, target, selected, settings, plugin_defines, product_labels):
    """Render one reached Swift target as a `flutter_apple_plugin_library`.

    Args:
        plugin: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        target: The local target struct from `plugin_local_targets`.
        selected: The selector's `struct(srcs, ...)` for the target.
        settings: The Swift setting entries.
        plugin_defines: The plugin's `apple_plugin_defines` entries.
        product_labels: The SwiftPM product labels the plugin's primary target links.

    Returns:
        The text of the `swift_library` rule that is emitted for the local target.
    """
    lines = [
        "flutter_apple_plugin_library(",
        "    name = %s," % starlark_string_literal(local_library_name(plugin, platform, target.name)),
        _render_src_list("srcs", getattr(selected, "srcs", [])),
        "    module_name = %s," % starlark_string_literal(target.module_name),
        "    platform = %s," % starlark_string_literal(platform),
    ]
    spec = (
        ("deps", _local_deps(target, product_labels)),
        ("copts", getattr(settings, "copts", [])),
        ("linkopts", getattr(settings, "linkopts", [])),
        ("private_includes", getattr(settings, "private_includes", [])),
    )
    for attr, entries in spec:
        rendered = swiftpm_render_list_attr(attr, [], entries)
        if rendered:
            lines.append(rendered)
    defines = _render_plugin_defines(plugin_defines)
    if defines:
        lines.append(defines)
    lines.extend(['    visibility = ["//visibility:public"],', ")"])
    return "\n".join([line for line in lines if line])

def _render_settings_struct(public_includes, settings):
    """Render the nested settings struct of one ObjC-only local library.

    Args:
        public_includes: The target's public header search directories.
        settings: The clang setting entries.

    Returns:
        The `settings = flutter_apple_plugin_objc_settings(...)` attribute text.
    """
    lines = ["    settings = flutter_apple_plugin_objc_settings("]
    entries = [
        ("includes", [struct(text = p, platforms = None) for p in public_includes]),
        ("copts", getattr(settings, "c_only", [])),
        ("cxxopts", getattr(settings, "cxx", [])),
        ("linkopts", getattr(settings, "linkopts", [])),
        ("private_includes", getattr(settings, "private_includes", [])),
    ]
    for attr, values in entries:
        rendered = swiftpm_render_list_attr(attr, [], values)
        if rendered:
            lines.extend(["    " + line for line in rendered.split("\n")])
    lines.append("    ),")
    return "\n".join(lines)

def _local_public_includes(target, selected):
    """The public header search directory of one C-family local target.

    Args:
        target: The local target struct.
        selected: The selector's file struct.

    Returns:
        A one-element list when the target has public headers, else [].
    """
    if not getattr(selected, "public_hdrs", []):
        return []
    public_path = getattr(target.target, "public_headers_path", "")
    return [target.dir + "/" + (public_path if public_path else "include")]

def _render_objc_local(plugin, platform, target, selected, settings, plugin_defines, product_labels):
    """Render one reached C-family target as an ObjC-only library.

    Args:
        plugin: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        target: The local target struct from `plugin_local_targets`.
        selected: The selector's file struct.
        settings: The clang setting entries.
        plugin_defines: The plugin's `apple_plugin_defines` entries.
        product_labels: The SwiftPM product labels the plugin's primary target links.

    Returns:
        The macro-call text.
    """
    srcs = getattr(selected, "c_srcs", []) + getattr(selected, "private_hdrs", [])
    lines = [
        "flutter_apple_plugin_objc_library(",
        "    name = %s," % starlark_string_literal(local_library_name(plugin, platform, target.name)),
        _render_src_list("srcs", srcs) or "    srcs = [],",
        _render_src_list("hdrs", getattr(selected, "public_hdrs", [])) or "    hdrs = [],",
        "    module_name = %s," % starlark_string_literal(target.module_name),
        "    platform = %s," % starlark_string_literal(platform),
    ]
    deps = swiftpm_render_list_attr("deps", [], _local_deps(target, product_labels))
    if deps:
        lines.append(deps)
    if [label for label in product_labels if swiftpm_is_model_label(label)]:
        lines.append("    dep_modules = True,")
    defines = _render_plugin_defines(plugin_defines)
    if defines:
        lines.append(defines)
    lines.extend([
        _render_settings_struct(_local_public_includes(target, selected), settings),
        '    visibility = ["//visibility:public"],',
        ")",
    ])
    return "\n".join(lines)

def _selected_xtool_files(selected):
    """Collect the compilable files a local target contributes to xtool.

    Args:
        selected: The selector's file struct.

    Returns:
        The file path list.
    """
    return (
        getattr(selected, "srcs", []) +
        getattr(selected, "c_srcs", []) +
        getattr(selected, "public_hdrs", []) +
        getattr(selected, "private_hdrs", [])
    )

def _settings_for(target, selected):
    """Pick the translated settings matching a target's source language.

    Args:
        target: The local target struct.
        selected: The selector's file struct.

    Returns:
        `struct(ok, detail, ...)`: the Swift or clang setting translation.
    """
    if getattr(selected, "srcs", []):
        s = getattr(target, "swift_settings", None)
        return s if s != None else apple_local_target_settings(target.target, target.dir, "swift")
    s = getattr(target, "clang_settings", None)
    return s if s != None else apple_local_target_settings(target.target, target.dir, "clang")

def _render_target_library(plugin, platform, target, selected, plugin_defines, product_labels):
    """Render one reached target by its selected source language.

    Args:
        plugin: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        target: The local target struct.
        selected: The selector's file struct.
        plugin_defines: The plugin's `apple_plugin_defines` entries.
        product_labels: The SwiftPM product labels the primary target links.

    Returns:
        `struct(ok, error, text)`.
    """
    settings = _settings_for(target, selected)
    if not getattr(settings, "ok", False):
        return struct(
            ok = False,
            error = "Flutter plugin %r: %s." % (plugin, getattr(settings, "detail", "unknown setting")),
            text = "",
        )
    if getattr(selected, "srcs", []):
        rendered_swift = _render_swift_local(plugin, platform, target, selected, settings, plugin_defines, product_labels)
        return struct(ok = True, error = "", text = rendered_swift)
    rendered_objc = _render_objc_local(plugin, platform, target, selected, settings, plugin_defines, product_labels)
    return struct(ok = True, error = "", text = rendered_objc)

def render_local_target_blocks(plugin, platform, targets, files_by_target, plugin_defines = [], product_labels = []):
    """Render one library per reached plugin-local target.

    Args:
        plugin: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        targets: The `plugin_local_targets(...).targets` list.
        files_by_target: Dict of target name to the selector's result.
        plugin_defines: The plugin's `apple_plugin_defines` entries, forwarded to
            every rendered target so a reached sibling compiles like the
            primary target.
        product_labels: The SwiftPM product labels the primary target links, which every
            reached sibling gets too.

    Returns:
        `struct(ok, error, text, labels, xtool_files)`.
    """
    blocks = []
    labels = []
    xtool_files = []
    for target in targets:
        selected = files_by_target.get(target.name, files_by_target.get(target.name.lower()))
        if selected == None:
            err = local_missing_dir_error(plugin, target.name, target.dir)
            return struct(ok = False, error = err, text = "", labels = [], xtool_files = [])
        if not getattr(selected, "ok", True):
            err = getattr(selected, "error", "unknown selector failure")
            return struct(ok = False, error = err, text = "", labels = [], xtool_files = [])
        if getattr(selected, "srcs", []) and getattr(selected, "c_srcs", []):
            err = "Flutter plugin %r: local target %r mixes Swift and C-family sources." % (plugin, target.name)
            return struct(ok = False, error = err, text = "", labels = [], xtool_files = [])
        rendered = _render_target_library(plugin, platform, target, selected, plugin_defines, product_labels)
        if not rendered.ok:
            return rendered
        blocks.append(rendered.text)
        labels.append(":" + local_library_name(plugin, platform, target.name))
        xtool_files.extend(_selected_xtool_files(selected))
    return struct(
        ok = True,
        error = "",
        text = "\n\n".join(blocks),
        labels = labels,
        xtool_files = sorted(xtool_files),
    )

_LOCAL_OBJC_MACRO_LOAD = (
    'load("@rules_flutter//flutter:macos.bzl", ' +
    '"flutter_apple_plugin_objc_library", "flutter_apple_plugin_objc_settings")'
)

def _local_deps_block(labels):
    """Render one `deps = [...]` block for the primary library.

    Args:
        labels: The local library labels.

    Returns:
        The attribute text, ending in a newline.
    """
    items = ["        %s," % starlark_string_literal(label) for label in labels]
    return "    deps = [\n%s\n    ],\n" % "\n".join(items)

def _local_target_block(content, plugin, platform, suffix):
    """Split the rendered BUILD around one primary library target.

    Args:
        content: The rendered spoke BUILD content.
        plugin: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        suffix: `""` for the rules_apple library, `"_xtool"` for xtool.

    Returns:
        `struct(found, head, block, tail)`.
    """
    marker = '    name = "%s_apple_%s%s",\n' % (plugin, platform, suffix)
    head, sep, tail = content.partition(marker)
    block, vis_sep, vis_tail = tail.partition("\n    visibility = ")
    if not sep or not vis_sep:
        return struct(found = False, head = "", block = "", tail = "")
    return struct(found = True, head = head + sep, block = block, tail = vis_sep + vis_tail)

def _local_insert_into_list(block, attr, labels):
    """Add labels to an existing Bazel list attribute in one target block.

    Args:
        block: The target's attribute text.
        attr: The attribute name (`deps`, `srcs`).
        labels: The item strings to add.

    Returns:
        `struct(found, block)`: `found` says whether the attribute existed, and `block` is the
        target text with the labels added.
    """
    marker = "    %s = " % attr
    start = block.find(marker)
    if start < 0:
        return struct(found = False, block = block)
    value_start = start + len(marker)
    rest = block[value_start:]
    additions = "\n".join(["        %s," % item for item in labels])
    if rest.startswith("[]"):
        return struct(found = True, block = block[:value_start] + "[\n" + additions + "\n    ]" + rest[2:])
    if rest.startswith("["):
        close = rest.find("\n    ]")
        if close < 0:
            return struct(found = False, block = block)
        patched_rest = rest[:close] + "\n" + additions + rest[close:]
        return struct(found = True, block = block[:value_start] + patched_rest)
    if rest.startswith("select("):
        return struct(found = True, block = block[:value_start] + "[\n" + additions + "\n    ] + " + rest)
    return struct(found = False, block = block)

def _patch_device_deps(content, plugin, platform, labels):
    """Add the local labels to the primary rules_apple library's deps.

    Args:
        content: The rendered spoke BUILD content.
        plugin: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        labels: The local library labels.

    Returns:
        The patched BUILD content.
    """
    parts = _local_target_block(content, plugin, platform, "")
    if not parts.found:
        fail("Flutter plugin %r: expected a `%s_apple_%s` library target for its local targets." % (plugin, plugin, platform))
    items = [starlark_string_literal(label) for label in labels]
    patched = _local_insert_into_list(parts.block, "deps", items)
    block = patched.block if patched.found else parts.block + "\n" + _local_deps_block(labels)
    return parts.head + block + parts.tail

def _patch_xtool_srcs(content, plugin, platform, files):
    """Append the local targets' files to the primary xtool library's srcs.

    Args:
        content: The rendered spoke BUILD content.
        plugin: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        files: The local target file paths.

    Returns:
        The patched BUILD content.
    """
    parts = _local_target_block(content, plugin, platform, "_xtool")
    if not parts.found:
        fail("Flutter plugin %r: expected a `%s_apple_%s_xtool` library target for its local targets." % (plugin, plugin, platform))
    items = [starlark_string_literal(path) for path in files]
    marker = "    srcs = "
    start = parts.block.find(marker)
    if start < 0:
        fail("Flutter plugin %r: expected `srcs` on `%s_apple_%s_xtool`." % (plugin, plugin, platform))
    value_start = start + len(marker)
    rest = parts.block[value_start:]
    additions = "\n".join(["        %s," % item for item in items])
    is_glob = rest.startswith("glob(")
    close_marker = "\n    )," if is_glob else "\n    ]"
    close = rest.find(close_marker)
    if close < 0:
        fail("Flutter plugin %r: malformed `srcs` on `%s_apple_%s_xtool`." % (plugin, plugin, platform))
    if is_glob:
        split_pos = close + len("\n    )")
        patched_rest = rest[:split_pos] + " + [\n" + additions + "\n    ]" + rest[split_pos:]
    elif rest.startswith("["):
        patched_rest = rest[:close] + "\n" + additions + rest[close:]
    else:
        fail("Flutter plugin %r: unsupported `srcs` on `%s_apple_%s_xtool`." % (plugin, plugin, platform))
    return parts.head + parts.block[:value_start] + patched_rest + parts.tail

# What `with_apple_swiftpm_deps` gives a library that links model packages.
_SWIFT_PACKAGE_COPTS = '\n    copts = ["-DSWIFT_PACKAGE"],'

def _find_attr_start(block, attr):
    """Return the start index of `    <attr> = ` at line start in `block`, or -1."""
    prefix = "    %s = " % attr
    if block.startswith(prefix):
        return 0
    idx = block.find("\n" + prefix)
    return idx + 1 if idx >= 0 else -1

def _scan_plain_list(rhs):
    """Parse a plain string-literal list `[...]` that ends the attribute, or return None."""
    if not rhs.startswith("["):
        return None
    items = []
    i = 1
    n = len(rhs)
    for _ in range(n + 1):
        for _ in range(n):
            if i < n and rhs[i] in (" ", "\t", "\n", "\r", ","):
                i += 1
            else:
                break
        if i >= n:
            return None
        if rhs[i] == "]":
            i += 1
            if i < n and rhs[i] == ",":
                i += 1
            if i == n or rhs[i] == "\n":
                return struct(items = items, end = i)
            return None
        if rhs[i] not in ('"', "'"):
            return None
        quote = rhs[i]
        i += 1
        body_start = i
        closed = False
        for _ in range(n):
            if i >= n:
                break
            if rhs[i] == quote:
                closed = True
                break
            i += 2 if rhs[i] == "\\" else 1
        if not closed:
            return None
        decoded = decode_starlark_escapes(rhs[body_start:i])
        if decoded.error:
            return None
        items.append(decoded.text)
        i += 1
    return None

def _remove_attr_slice(block, start, end):
    """Remove `block[start:end]` and its separating newline without doubling newlines."""
    if start > 0:
        return block[:start - 1] + block[end:]
    if end < len(block) and block[end] == "\n":
        return block[end + 1:]
    return block[end:]

def _merge_existing_objc_copts(block, start, entries):
    """Append `entries` onto an existing `objc_copts` attribute in `block`, or return None."""
    rhs_start = start + len("    objc_copts = ")
    rhs = block[rhs_start:]
    scanned = _scan_plain_list(rhs)
    if scanned != None:
        stripped = _remove_attr_slice(block, start, rhs_start + scanned.end)
        rendered_attr = swiftpm_render_list_attr("objc_copts", scanned.items, entries)
        return (stripped + "\n" + rendered_attr) if stripped else rendered_attr
    sel_marker = "\n    }),"
    sel_end = rhs.find(sel_marker)
    if sel_end >= 0:
        after_sel = sel_end + len(sel_marker)
        if after_sel == len(rhs) or rhs[after_sel] == "\n":
            rendered_extra = swiftpm_render_list_attr("objc_copts", [], entries)
            extra_rhs = rendered_extra[len("    objc_copts = "):]
            comma_pos = rhs_start + after_sel - 1
            return block[:comma_pos] + " +\n    " + extra_rhs + block[comma_pos + 1:]
    return None

def _patch_primary_settings(content, plugin, platform, attrs):
    """Add the primary target's translated settings to its rules_apple library.

    The `xtool` library is left as it is: it refuses `objc_copts` and `private_includes`, and its
    one compile takes no target-local settings (as for the plugin's other targets).

    Args:
        content: The rendered spoke BUILD content.
        plugin: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        attrs: The `primary_settings_attrs(...).attrs` pairs.

    Returns:
        The patched BUILD content.
    """
    if not attrs:
        return content
    parts = _local_target_block(content, plugin, platform, "")
    if not parts.found:
        fail("Flutter plugin %r: expected a `%s_apple_%s` library target for its settings." % (plugin, plugin, platform))
    block = parts.block
    swift_pkg_prefix = '    copts = ["-DSWIFT_PACKAGE"],'
    for attr, entries in attrs:
        base = []
        if attr == "copts" and _SWIFT_PACKAGE_COPTS in block:
            base = ["-DSWIFT_PACKAGE"]
            block = block.replace(_SWIFT_PACKAGE_COPTS, "", 1)
        elif attr == "copts" and (block == swift_pkg_prefix or block.startswith(swift_pkg_prefix + "\n")):
            base = ["-DSWIFT_PACKAGE"]
            block = block[len(swift_pkg_prefix) + 1:] if block.startswith(swift_pkg_prefix + "\n") else ""
        else:
            existing = _find_attr_start(block, attr)
            if existing >= 0:
                if attr == "objc_copts":
                    merged = _merge_existing_objc_copts(block, existing, entries)
                    if merged != None:
                        block = merged
                        continue
                fail("Flutter plugin %r: `%s_apple_%s` already sets `%s`." % (plugin, plugin, platform, attr))
        rendered_attr = swiftpm_render_list_attr(attr, base, entries)
        block = (block + "\n" + rendered_attr) if block else rendered_attr
    return parts.head + block + parts.tail

def with_apple_local_targets(content, plugin, platform, rendered):
    """Splice one platform's local libraries and primary settings into the rendered spoke BUILD.

    Args:
        content: The rendered spoke BUILD content.
        plugin: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        rendered: The platform's `render_local_target_blocks` result; its optional `primary`
            holds the `primary_settings_attrs(...).attrs` of the primary target.

    Returns:
        The patched BUILD content.
    """
    content = _patch_primary_settings(content, plugin, platform, getattr(rendered, "primary", []))
    if not rendered.text:
        return content
    content = content + "\n" + rendered.text
    content = _patch_device_deps(content, plugin, platform, rendered.labels)
    if rendered.xtool_files:
        content = _patch_xtool_srcs(content, plugin, platform, rendered.xtool_files)
    if "flutter_apple_plugin_objc_library(" in rendered.text and _LOCAL_OBJC_MACRO_LOAD not in content:
        content = _LOCAL_OBJC_MACRO_LOAD + "\n" + content
    return content
