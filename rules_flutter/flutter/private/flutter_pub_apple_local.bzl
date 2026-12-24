"""Plugin-local SwiftPM targets of a Flutter plugin's own `Package.swift`.

A Flutter plugin may split its native code over several same-package
targets: `image_picker_ios` keeps its pigeon types in an
`image_picker_ios_objc` target, and `video_player_avfoundation` has one
target per Apple platform. CocoaPods builds every target SwiftPM resolves;
the pub spoke used to build only the one target whose directory matched
`Sources/<pkg>`, so the others were never compiled.

This file walks the plugin manifest's library products and same-package
target dependencies, then renders one library per reached target, and
translates the primary target's own settings onto the primary library. The
primary library depends on those libraries. The walk keeps the manifest's
target settings so `.headerSearchPath`, `.define`, `exclude:` and
`publicHeadersPath:` reach the generated libraries exactly as they do for a
hub SwiftPM package.
"""

load(":flutter_apple_plugin_defines.bzl", "dedupe_plugin_defines")
load(
    ":flutter_pub_apple.bzl",
    "apple_refused",
    "detect_apple_swiftpm_deps",
    "keep_apple_own_ios_library",
    "with_apple_resource_libs",
    "with_apple_swiftpm_deps",
)
load(":flutter_pub_apple_byname.bzl", "apple_swiftpm_names_product", "apple_swiftpm_nonprimary_product_error")
load(":flutter_pub_apple_local_refusal.bzl", "local_manifest_decision")
load(
    ":flutter_pub_apple_local_targets.bzl",
    "local_library_name",
    "local_missing_dir_error",
    "local_settings_bundle",
    "primary_settings_attrs",
    _render_local_target_blocks = "render_local_target_blocks",
    _with_apple_local_targets = "with_apple_local_targets",
)
load(":flutter_pub_apple_pods.bzl", "missing_macos_pods")
load(":flutter_pub_apple_unbuildable.bzl", "tool_configuration_public", "unbuildable_apple_bzl")
load(":flutter_pub_swiftpm_own.bzl", "swiftpm_own_binary_plan")
load(":flutter_pub_walk.bzl", "PUB_WALK_BOUND", "has_files_bound_error")
load(":podspec_read.bzl", "splice_apple_podspec_link_settings", "with_apple_podspecs")
load(":podspec_read_xcconfig.bzl", "active_podspec_defines")
load(":starlark_literal.bzl", "starlark_string_literal")
load(":swiftpm_manifest.bzl", "parse_swiftpm_package", "swiftpm_env_set_error")
load(":swiftpm_manifest_lex.bzl", "lex_swiftpm_manifest", "swiftpm_first_content_line")
load(":swiftpm_package.bzl", "swiftpm_is_code_file", "swiftpm_select_target_files")
load(":swiftpm_translate.bzl", "swiftpm_c99name", "swiftpm_is_model_label")

visibility(["//flutter/..."])

_LOCAL_SPECIAL_KINDS = ["executableTarget", "systemLibrary", "plugin", "macro"]

_LOCAL_SKIPPED_ARGS = ["resources", "plugins", "defaultLocalization", "pkgConfig", "providers", "packageAccess"]

def _local_special_error(plugin, target):
    """Refuse reached targets whose kind rules_apple cannot build.

    Args:
        plugin: The pub plugin name, for messages.
        target: The reached target struct.

    Returns:
        The refusal string.
    """
    kind = getattr(target, "kind", "target")
    msg = "Flutter plugin %r: target %r has unsupported kind `%s`."
    return msg % (plugin, getattr(target, "name", ""), kind)

def _local_missing_binary_error(plugin, name, platform, has_swiftpm_model):
    """Refusal naming a reached binary target whose `own.binary_targets` entry is absent."""
    if platform == "macos":
        return "Flutter plugin %r: binary target %r in its macOS `Package.swift` is not supported yet (see #485 / #565)." % (plugin, name)
    if has_swiftpm_model:
        return "Flutter plugin %r: its `Package.swift` reaches binary target %r, which is not in `swiftpm_model.json` (`own.binary_targets`). Please pin again with `bazel run //:swiftpm_pin`." % (plugin, name)
    return "Flutter plugin %r: its `Package.swift` reaches binary target %r, which requires `swiftpm_model.json`: pin again with `bazel run //:swiftpm_pin` and set `flutter.pub(swiftpm_model = \"//:swiftpm_model.json\")`." % (plugin, name)

def _local_target_dir(manifest_dir, target):
    """The package-relative directory one manifest target lives in.

    Args:
        manifest_dir: The manifest's package-relative directory.
        target: The parsed target struct (`path`, `name`).

    Returns:
        The target directory.
    """
    path = getattr(target, "path", "")
    suffix = path if path else "Sources/" + getattr(target, "name", "")
    return manifest_dir + "/" + suffix

def _local_target_by_name(targets, name):
    """Find one target in the parsed manifest by its case-insensitive name.

    Args:
        targets: The parsed target list.
        name: The target name to search for.

    Returns:
        The target struct, or None when missing.
    """
    lower = name.lower()
    for target in targets:
        target_name = getattr(target, "name", "")
        if target_name == name or target_name.lower() == lower:
            return target
    return None

def _local_primary_target(model, manifest_dir, primary_dir):
    """Pick the manifest target matching the primary globbed directory.

    Args:
        model: The parsed plugin manifest model.
        manifest_dir: The manifest's package-relative directory.
        primary_dir: The package-relative directory the spoke globs.

    Returns:
        The primary target struct, or None when nothing matches.
    """
    for target in getattr(model, "targets", []):
        if getattr(target, "kind", "target") != "target":
            continue
        if _local_target_dir(manifest_dir, target) == primary_dir:
            return target
    return None

def _local_binary_label(binary_labels, name):
    """Look up a binary target's label by exact or case-insensitive name, or None."""
    if name in binary_labels:
        return binary_labels[name]
    lower = name.lower()
    for k, v in binary_labels.items():
        if k.lower() == lower:
            return v
    return None

def _local_append_reached(plugin, target, reached, stack, platform = "ios", binary_labels = {}, has_swiftpm_model = False):
    """Mark one target reached and queue it for the same-dependency walk.

    Args:
        plugin: The pub plugin name, for messages.
        target: The target struct to visit.
        reached: The reached-name dict (mutated in place).
        stack: The pending-name list (mutated in place).
        platform: `"ios"` or `"macos"`.
        binary_labels: Map of `own.binary_targets` name to Bazel import label.
        has_swiftpm_model: Whether the hub uses a `swiftpm_model.json`.

    Returns:
        "" or the refusal naming an untranslatable special target.
    """
    name = getattr(target, "name", "")
    if not name:
        return "Flutter plugin %r: a manifest target has no name." % plugin
    if name in reached:
        return ""
    kind = getattr(target, "kind", "target")
    if kind == "binaryTarget":
        if _local_binary_label(binary_labels, name) == None:
            return _local_missing_binary_error(plugin, name, platform, has_swiftpm_model)
        reached[name] = name
        reached[name.lower()] = name
        return ""
    if kind in _LOCAL_SPECIAL_KINDS:
        return _local_special_error(plugin, target)
    if kind == "testTarget":
        return "Flutter plugin %r: target %r depends on test target %r, which is ignored." % (plugin, plugin, name)
    reached[name] = name
    reached[name.lower()] = name
    stack.append(name)
    return ""

def _local_seed_products(plugin, model, reached, stack, platform = "ios", binary_labels = {}, has_swiftpm_model = False):
    """Seed reachability from every `.library` product's targets.

    Args:
        plugin: The pub plugin name, for messages.
        model: The parsed plugin manifest model.
        reached: The reached-name dict (mutated in place).
        stack: The pending-name list (mutated in place).
        platform: `"ios"` or `"macos"`.
        binary_labels: Map of `own.binary_targets` name to Bazel import label.
        has_swiftpm_model: Whether the hub uses a `swiftpm_model.json`.

    Returns:
        "" or the refusal for an unknown or untranslatable target.
    """
    for product in getattr(model, "products", []):
        if getattr(product, "kind", "") != "library":
            continue
        for name in getattr(product, "targets", []):
            target = _local_target_by_name(getattr(model, "targets", []), name)
            if target == None:
                return "Flutter plugin %r: product %r names unknown target %r." % (plugin, getattr(product, "name", ""), name)
            refused = _local_append_reached(plugin, target, reached, stack, platform = platform, binary_labels = binary_labels, has_swiftpm_model = has_swiftpm_model)
            if refused:
                return refused
    return ""

def _local_dep_applies(dep, platform):
    """Whether one same-package dependency applies on a platform.

    Args:
        dep: The parsed dependency reference.
        platform: `"ios"` or `"macos"`.

    Returns:
        True when the dependency is built on the platform.
    """
    condition = getattr(dep, "condition", None)
    if condition == None:
        return True
    return platform in getattr(condition, "platforms", [])

def _local_follow_dependencies(plugin, model, primary, reached, stack, platform, binary_labels = {}, has_swiftpm_model = False):
    """Follow the queued targets' same-package dependencies.

    Args:
        plugin: The pub plugin name, for messages.
        model: The parsed plugin manifest model.
        primary: The primary target struct.
        reached: The reached-name dict (mutated in place).
        stack: The pending-name list (mutated in place).
        platform: `"ios"` or `"macos"`.
        binary_labels: Map of `own.binary_targets` name to Bazel import label.
        has_swiftpm_model: Whether the hub uses a `swiftpm_model.json`.

    Returns:
        "" or the refusal for an unknown or untranslatable target.
    """
    targets = getattr(model, "targets", [])
    local = [getattr(other, "name", "").lower() for other in targets if getattr(other, "name", "")]
    for _ in range(len(targets) + 1):
        if not stack:
            break
        current = _local_target_by_name(targets, stack.pop())
        refused = apple_swiftpm_nonprimary_product_error(plugin, model, primary, current, platform)
        if refused:
            return refused
        for dep in getattr(current, "deps", []):
            if apple_swiftpm_names_product(dep, local):
                continue
            if getattr(dep, "kind", "") != "same" or not _local_dep_applies(dep, platform):
                continue
            name = getattr(dep, "name", "")
            target = _local_target_by_name(targets, name)
            if target == None:
                return "Flutter plugin %r: target %r depends on unknown target %r." % (plugin, getattr(current, "name", ""), name)
            refused = _local_append_reached(plugin, target, reached, stack, platform = platform, binary_labels = binary_labels, has_swiftpm_model = has_swiftpm_model)
            if refused:
                return refused
    return ""

def _local_walk_reachable(plugin, model, primary, platform, binary_labels = {}, has_swiftpm_model = False):
    """Collect the library products and same-target dependencies reached.

    Args:
        plugin: The pub plugin name, for messages.
        model: The parsed plugin manifest model.
        primary: The primary target struct.
        platform: `"ios"` or `"macos"`.
        binary_labels: Map of `own.binary_targets` name to Bazel import label.
        has_swiftpm_model: Whether the hub uses a `swiftpm_model.json`.

    Returns:
        `struct(ok, error, reached)`: `reached` maps target names to True.
    """
    reached = {}
    stack = []
    error = _local_seed_products(plugin, model, reached, stack, platform = platform, binary_labels = binary_labels, has_swiftpm_model = has_swiftpm_model)
    error = error or _local_append_reached(plugin, primary, reached, stack, platform = platform, binary_labels = binary_labels, has_swiftpm_model = has_swiftpm_model)
    error = error or _local_follow_dependencies(plugin, model, primary, reached, stack, platform, binary_labels = binary_labels, has_swiftpm_model = has_swiftpm_model)
    if error:
        return struct(ok = False, error = error, reached = {})
    return struct(ok = True, error = "", reached = reached)

def _local_edges(plugin, platform, target, reached, primary_name, binary_labels = {}):
    """The rendered same-package library labels one local target needs.

    Args:
        plugin: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        target: The parsed target struct.
        reached: The reached-name dict.
        primary_name: The primary target's manifest name.
        binary_labels: Map of `own.binary_targets` name to Bazel import label.

    Returns:
        The `struct(text, platforms)` dependency entries.
    """
    edges = []
    for dep in getattr(target, "deps", []):
        if getattr(dep, "kind", "") != "same":
            continue
        name = getattr(dep, "name", "")
        if name not in reached and name.lower() not in reached:
            continue
        condition = getattr(dep, "condition", None)
        platforms = getattr(condition, "platforms", None) if condition else None
        if platforms and platform not in platforms:
            continue
        bin_label = _local_binary_label(binary_labels, name)
        if bin_label != None:
            label = bin_label
        elif name == primary_name:
            label = ":%s_apple_%s" % (plugin, platform)
        else:
            label = ":%s" % local_library_name(plugin, platform, name)
        edges.append(struct(text = label, platforms = platforms))
    return edges

def plugin_local_targets(plugin, model, manifest_dir, primary_dir, platform, binary_labels = {}, has_swiftpm_model = False):
    """Collect the reached same-package targets of one plugin manifest.

    Args:
        plugin: The pub plugin name, for messages.
        model: The parsed plugin manifest model.
        manifest_dir: The manifest's package-relative directory.
        primary_dir: The primary target's package-relative directory.
        platform: `"ios"` or `"macos"`.
        binary_labels: Map of `own.binary_targets` name to Bazel import label.
        has_swiftpm_model: Whether the hub uses a `swiftpm_model.json`.

    Returns:
        `struct(ok, error, targets, primary, binary_deps, has_binaries)`: `targets` holds the
        reached sibling targets in manifest order, `binary_deps` holds binary import labels reached
        by the primary target or directly by `.library` products, and `has_binaries` is True when any
        binary target was reached.
    """
    primary = _local_primary_target(model, manifest_dir, primary_dir)
    if primary == None:
        return struct(ok = True, error = "", targets = [], primary = None, binary_deps = [], has_binaries = False)
    primary_name = getattr(primary, "name", "")
    walked = _local_walk_reachable(plugin, model, primary, platform, binary_labels = binary_labels, has_swiftpm_model = has_swiftpm_model)
    if not walked.ok:
        return struct(ok = False, error = walked.error, targets = [], primary = primary, binary_deps = [], has_binaries = False)
    out = []
    reached_binary_names = {}
    binary_label_set = {v: True for v in binary_labels.values()}
    for target in getattr(model, "targets", []):
        name = getattr(target, "name", "")
        if walked.reached.get(name) == None or name == primary_name:
            continue
        kind = getattr(target, "kind", "target")
        if kind == "binaryTarget":
            reached_binary_names[name] = True
            continue
        target_dir = _local_target_dir(manifest_dir, target)
        if kind != "target":
            return struct(
                ok = False,
                error = _local_special_error(plugin, target),
                targets = [],
                primary = primary,
                binary_deps = [],
                has_binaries = False,
            )
        settings = local_settings_bundle(target, target_dir)
        edges = _local_edges(plugin, platform, target, walked.reached, primary_name, binary_labels = binary_labels)
        out.append(struct(
            name = name,
            dir = target_dir,
            directory = target_dir,
            path = target_dir,
            module_name = swiftpm_c99name(name),
            kind = kind,
            target = target,
            settings = settings.settings,
            clang_settings = settings.clang_settings,
            swift_settings = settings.swift_settings,
            edges = edges,
            has_binary_deps = bool([e for e in edges if e.text in binary_label_set]),
        ))
    binary_deps = []
    for edge in _local_edges(plugin, platform, primary, walked.reached, primary_name, binary_labels = binary_labels):
        if edge.text in binary_label_set and edge.text not in binary_deps:
            binary_deps.append(edge.text)
    for product in getattr(model, "products", []):
        if getattr(product, "kind", "") != "library":
            continue
        for tname in getattr(product, "targets", []):
            canonical = walked.reached.get(tname, walked.reached.get(tname.lower(), ""))
            if canonical in reached_binary_names:
                label = _local_binary_label(binary_labels, canonical)
                if label != None and label not in binary_deps:
                    binary_deps.append(label)
    return struct(
        ok = True,
        error = "",
        targets = out,
        primary = primary,
        binary_deps = binary_deps,
        has_binaries = bool(reached_binary_names),
    )

def _apple_local_read_tree(ctx, root, plugin):
    """Read a target directory into the selector's file and dir dicts.

    Args:
        ctx: The spoke's repository context.
        root: The package-relative target directory.
        plugin: The pub plugin name, for the bound failure.

    Returns:
        `struct(files, dirs)`: path dicts rooted at the repository.
    """
    files = {}
    dirs = {}
    stack = [root]
    for _ in range(PUB_WALK_BOUND):
        if not stack:
            break
        current = stack.pop()
        for child in ctx.path(current).readdir():
            full = current + "/" + child.basename
            if child.is_dir:
                dirs[full] = True
                stack.append(full)
            else:
                files[full] = True
    if stack:
        fail(has_files_bound_error(plugin, root, PUB_WALK_BOUND))
    return struct(files = files, dirs = dirs)

def _apple_local_code_files(files):
    """Keep the code and header files the selector translates.

    Args:
        files: The target tree's repo-relative file dict.

    Returns:
        The filtered path dict.
    """
    kept = {}
    for p in files:
        base = p[p.rfind("/") + 1:]
        if base.endswith(".swift") or swiftpm_is_code_file(base):
            kept[p] = True
    return kept

def local_target_files(ctx, plugin, targets):
    """Select each local target's sources from the spoke checkout.

    Args:
        ctx: The spoke's repository context.
        plugin: The pub plugin name.
        targets: The `plugin_local_targets(...).targets` list.

    Returns:
        `struct(ok, error, files)`: `files` maps target name to the
        selector's result, or `error` names the missing directory.
    """
    selected = {}
    for target in targets:
        root = ctx.path(target.dir)
        if not root.exists or not root.is_dir:
            err = local_missing_dir_error(plugin, target.name, target.dir)
            return struct(ok = False, error = err, files = {})
        tree = _apple_local_read_tree(ctx, target.dir, plugin)
        result = swiftpm_select_target_files(
            plugin,
            target.target,
            target.dir,
            _apple_local_code_files(tree.files),
            tree.dirs,
        )
        if not result.ok:
            return struct(ok = False, error = result.error, files = {})
        selected[target.name] = result
    return struct(ok = True, error = "", files = selected)

def _token_depths(tokens):
    """The paren/bracket depth before each token.

    Args:
        tokens: The lexed manifest token list.

    Returns:
        The depth list, one entry per token.
    """
    depths = []
    depth = 0
    for token in tokens:
        depths.append(depth)
        if token.kind == "punct" and token.text in ("(", "["):
            depth += 1
        elif token.kind == "punct" and token.text in (")", "]"):
            depth -= 1
    return depths

def _is_keyword_argument(tokens, index, keywords):
    """True when token `index` opens a `keyword:` argument to drop.

    Args:
        tokens: The lexed manifest token list.
        index: The token to inspect.
        keywords: The argument names to drop.

    Returns:
        True for a matching word followed by a colon.
    """
    if tokens[index].kind != "word" or tokens[index].text not in keywords:
        return False
    return index + 1 < len(tokens) and tokens[index + 1].kind == "punct" and tokens[index + 1].text == ":"

def _skip_keyword_argument(tokens, depths, start):
    """Return the index one past one keyword argument's value.

    Args:
        tokens: The lexed manifest token list.
        depths: The per-token depth list from `_token_depths`.
        start: The keyword token's index.

    Returns:
        The index after the value's comma, or at its closing bracket.
    """
    target_depth = depths[start]
    i = start + 1
    for _ in range(len(tokens) + 1):
        if i >= len(tokens):
            break
        if depths[i] == target_depth and tokens[i].kind == "punct":
            if tokens[i].text == ",":
                return i + 1
            if tokens[i].text in (")", "]"):
                return i
        i += 1
    return i

def _strip_tokens(tokens, keywords):
    """Drop the skipped keyword arguments from a token list.

    Args:
        tokens: The lexed manifest token list.
        keywords: The argument names to drop.

    Returns:
        The token list without those arguments and their values.
    """
    depths = _token_depths(tokens)
    out = []
    i = 0
    for _ in range(len(tokens) + 1):
        if i >= len(tokens):
            break
        if _is_keyword_argument(tokens, i, keywords):
            i = _skip_keyword_argument(tokens, depths, i)
            continue
        out.append(tokens[i])
        i += 1
    return out

def _render_tokens(tokens):
    """Render a token list as manifest text the parser accepts.

    Args:
        tokens: The token list to render.

    Returns:
        The manifest body text.
    """
    parts = []
    for t in tokens:
        item = "\n" if t.kind == "nl" else ('"""' + t.text + '""" ' if t.kind == "str" else t.text + " ")
        parts.append(item)
    return "".join(parts)

def parse_plugin_local_package(plugin, text):
    """Parse a plugin manifest with target settings kept.

    Args:
        plugin: The pub plugin name, for messages.
        text: The `Package.swift` text.

    Returns:
        The strict parser's `struct(ok, error, model)`.
    """
    lexed = lex_swiftpm_manifest(text, plugin)
    if not lexed.ok:
        return struct(ok = False, error = lexed.error, model = None)
    first = swiftpm_first_content_line(text)
    if not first.ok:
        return struct(ok = False, error = first.error, model = None)
    stripped = _strip_tokens(lexed.tokens, _LOCAL_SKIPPED_ARGS)
    rendered = first.line + "\n" + _render_tokens(stripped)
    return parse_swiftpm_package(plugin, rendered)

def _local_primary_dir(manifest_dir, srcs_dirs):
    """Find the primary source directory belonging to one manifest.

    Args:
        manifest_dir: The manifest's package-relative directory.
        srcs_dirs: The platform's detected source directories.

    Returns:
        The first source directory under the manifest, or "".
    """
    for src_dir in srcs_dirs:
        if src_dir == manifest_dir or src_dir.startswith(manifest_dir + "/"):
            return src_dir
    return ""

def render_local_target_blocks(plugin, platform, targets, files_by_target, plugin_defines = [], product_labels = []):
    """Render one library per reached plugin-local target.

    Args:
        plugin: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        targets: The `plugin_local_targets(...).targets` list.
        files_by_target: Dict of target name to the selector's result.
        plugin_defines: The plugin's `apple_plugin_defines` entries.
        product_labels: The SwiftPM product labels the primary target links, which every
            reached sibling gets too.

    Returns:
        `struct(ok, error, text, labels)`.
    """
    return _render_local_target_blocks(plugin, platform, targets, files_by_target, plugin_defines, product_labels)

def _local_other_source_dirs(ctx, manifest_dir, primary_dir):
    """List the directories under a manifest's `Sources` besides the primary.

    Args:
        ctx: The spoke's repository context.
        manifest_dir: The manifest's package-relative directory.
        primary_dir: The primary source directory.

    Returns:
        The other directory paths, empty when `Sources` does not exist.
    """
    sources = ctx.path(manifest_dir + "/Sources")
    if not sources.exists:
        return []
    primary = str(ctx.path(primary_dir))
    return [str(e) for e in sources.readdir() if e.is_dir and str(e) != primary]

def _primary_is_swift(ctx, plugin, primary_dir):
    """Whether the primary target's sources are Swift (it has `.swift` files and no `.m`/`.mm`).

    Args:
        ctx: The spoke's repository context.
        plugin: The pub plugin name, for the bound failure.
        primary_dir: The primary target's package-relative directory.

    Returns:
        True for a Swift target, False for a C-family (or mixed) one.
    """
    swift = False
    for path in _apple_local_read_tree(ctx, primary_dir, plugin).files:
        if path.endswith(".m") or path.endswith(".mm"):
            return False
        swift = swift or path.endswith(".swift")
    return swift

def _detect_platform_local_targets(ctx, plugin, platform, srcs_dirs, podspec_defines, errors = None, product_labels = [], binary_labels = {}, has_swiftpm_model = False):
    """Read and render one platform's plugin-local targets.

    Args:
        ctx: The spoke's repository context.
        plugin: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        srcs_dirs: The platform's detected source directories.
        podspec_defines: The platform podspec's static `GCC_PREPROCESSOR_DEFINITIONS`.
        errors: None to fail on a `Package.swift` refusal, or a dict that
            receives it under `platform` (the platform then renders nothing).
        product_labels: The SwiftPM product labels the primary target links.
        binary_labels: Map of `own.binary_targets` name to Bazel import label.
        has_swiftpm_model: Whether the hub uses a `swiftpm_model.json`.

    Returns:
        `struct(ok, error, text, labels, primary, binary_deps, has_binaries)`: `primary` holds the
        `primary_settings_attrs` of the primary target.
    """
    empty = struct(ok = True, error = "", text = "", labels = [], primary = [], binary_deps = [], has_binaries = False)
    if not srcs_dirs:
        return empty
    user_defines = ctx.attr.plugin_defines if hasattr(ctx.attr, "plugin_defines") else []
    plugin_defines = dedupe_plugin_defines(podspec_defines + user_defines)
    for manifest_dir in [platform + "/" + plugin, "darwin/" + plugin]:
        manifest = manifest_dir + "/Package.swift"
        primary_dir = _local_primary_dir(manifest_dir, srcs_dirs)
        if not primary_dir or not ctx.path(manifest).exists:
            continue
        text = ctx.read(manifest)
        res = local_manifest_decision(
            plugin,
            text,
            parse_plugin_local_package(plugin, text),
            _local_other_source_dirs(ctx, manifest_dir, primary_dir),
        )
        if not res.ok:
            apple_refused(errors, platform, res.error)
            return empty
        parsed = res.parsed
        if not parsed.ok:
            continue
        env_error = swiftpm_env_set_error(plugin, parsed.model.env_reads, ctx, True)
        if env_error:
            apple_refused(errors, platform, env_error)
            return empty
        locals = plugin_local_targets(
            plugin,
            parsed.model,
            manifest_dir,
            primary_dir,
            platform,
            binary_labels = binary_labels,
            has_swiftpm_model = has_swiftpm_model,
        )
        if not locals.ok:
            apple_refused(errors, platform, locals.error)
            return empty
        primary = struct(ok = True, error = "", attrs = [])
        if locals.primary != None:
            primary = primary_settings_attrs(plugin, locals.primary, primary_dir, _primary_is_swift(ctx, plugin, primary_dir))
        if not primary.ok:
            apple_refused(errors, platform, primary.error)
            return empty
        if not locals.targets and not locals.binary_deps and not locals.has_binaries:
            if primary.attrs:
                return struct(ok = True, error = "", text = "", labels = [], primary = primary.attrs, binary_deps = [], has_binaries = False)
            continue
        if not locals.targets:
            return struct(
                ok = True,
                error = "",
                text = "",
                labels = [],
                primary = primary.attrs,
                binary_deps = locals.binary_deps,
                has_binaries = locals.has_binaries,
            )
        files = local_target_files(ctx, plugin, locals.targets)
        if not files.ok:
            apple_refused(errors, platform, files.error)
            return empty
        rendered = render_local_target_blocks(
            plugin,
            platform,
            locals.targets,
            files.files,
            plugin_defines = plugin_defines,
            product_labels = product_labels,
        )
        if not rendered.ok:
            apple_refused(errors, platform, rendered.error)
            return empty
        return struct(
            ok = True,
            error = "",
            text = rendered.text,
            labels = rendered.labels,
            primary = primary.attrs,
            binary_deps = locals.binary_deps,
            has_binaries = locals.has_binaries,
        )
    return empty

def detect_apple_local_targets(ctx, plugin, apple, errors = None, product_labels = None, ios_binary_labels = {}):
    """Detect and render the plugin-local targets of both Apple platforms.

    Args:
        ctx: The spoke's repository context.
        plugin: The pub plugin name.
        apple: The `detect_apple_plugin_sources` struct.
        errors: None to fail on a `Package.swift` refusal, or a dict that
            receives it under the platform.
        product_labels: `struct(macos, ios)` of the SwiftPM product labels the primary target
            links on each platform, which the plugin's sibling targets get too.
        ios_binary_labels: Map of `own.binary_targets` name to Bazel import label for iOS.

    Returns:
        `struct(macos, ios)`: each platform's rendered local targets.
    """
    if hasattr(ctx.attr, "plugin_native_deps") and ctx.attr.plugin_native_deps != None:
        empty = struct(ok = True, error = "", text = "", labels = [], binary_deps = [], has_binaries = False)
        return struct(macos = empty, ios = empty)
    has_swiftpm_model = getattr(ctx.attr, "has_swiftpm_model", False)
    return struct(
        macos = _detect_platform_local_targets(
            ctx,
            plugin,
            "macos",
            apple.macos_srcs,
            active_podspec_defines(apple, "macos"),
            errors,
            product_labels.macos if product_labels else [],
        ),
        ios = _detect_platform_local_targets(
            ctx,
            plugin,
            "ios",
            apple.ios_srcs,
            active_podspec_defines(apple, "ios"),
            errors,
            product_labels.ios if product_labels else [],
            binary_labels = ios_binary_labels,
            has_swiftpm_model = has_swiftpm_model,
        ),
    )

def unbuildable_apple_content(content, plugin, errors):
    """Make each refused Apple platform fail where an Apple target analyses it.

    Both `flutter_apple_plugin_library` targets of a refused platform gain a
    dependency on a target that fails analysis with the refusal, so an Apple
    build of the plugin fails naming it, while a web, Android or desktop
    build (whose `apple_libs` select never reaches those targets) does not.

    Args:
        content: The rendered spoke BUILD content.
        plugin: The pub plugin name.
        errors: Dict of refused platform to its refusal.

    Returns:
        The BUILD content, unchanged when `errors` is empty.
    """
    if not errors:
        return content
    labels = {
        platform: [":{plugin}_apple_{platform}_unbuildable".format(plugin = plugin, platform = platform)]
        for platform in errors
    }
    content = with_apple_swiftpm_deps(content, plugin, labels.get("macos", []), labels.get("ios", []), own_library = False)
    targets = []
    for platform in sorted(errors):
        message = (
            "Flutter plugin {plugin}: its {platform} side cannot be built: {error}\n" +
            "Only an Apple build of the plugin needs it; builds for other platforms do not."
        ).format(plugin = repr(plugin), platform = platform, error = errors[platform])
        targets.append("""
flutter_apple_plugin_unbuildable(
    name = "{plugin}_apple_{platform}_unbuildable",
    message = {message},
    tags = ["manual"],
)
""".format(plugin = plugin, platform = platform, message = starlark_string_literal(message)))
    return (
        'load(":apple_unbuildable.bzl", "flutter_apple_plugin_unbuildable")\n' +
        content +
        "".join(targets)
    )

# The fields of a `detect_apple_plugin_sources` struct, which `_apple_without` copies.
_APPLE_FIELDS = (
    "macos_srcs",
    "ios_srcs",
    "macos_includes",
    "ios_includes",
    "macos_manifests",
    "ios_manifests",
    "macos_privacy_bundles",
    "ios_privacy_bundles",
    "macos_podspec",
    "ios_podspec",
    "macos_podspec_error",
    "ios_podspec_error",
)

def _apple_without(apple, refused):
    """`apple` with no sources on the platforms of `refused`, whose native dependencies are not resolved."""
    if not refused:
        return apple
    fields = {name: getattr(apple, name) for name in _APPLE_FIELDS if hasattr(apple, name)}
    for platform in refused:
        fields[platform + "_srcs"] = []
    return struct(**fields)

def _has_ios_swiftpm_manifest(ctx, plugin):
    """Whether the spoke ships an iOS or shared Darwin `Package.swift`."""
    for manifest_dir in ("ios/" + plugin, "darwin/" + plugin):
        if ctx.path(manifest_dir + "/Package.swift").exists:
            return True
    return False

def _pods_only_swiftpm_error(plugin, pod_deps):
    """The refusal when a `swiftpm_model` hub reaches a pods-only plugin with pod dependencies."""
    return (
        "it has no `Package.swift` and its podspec depends on {what} {pods}: " +
        "pin its pods with `apple_model.pin(swiftpm_model = ...)` and `bazel run //:apple_pin`, " +
        "and load `flutter_ios_app` from `@apple_model//:defs.bzl` (or map it with " +
        "`flutter.pub(apple_plugin_deps = {{{plugin}: \"<label>\"}})`)."
    ).format(
        what = "pod" if len(pod_deps) == 1 else "pods",
        pods = ", ".join(pod_deps),
        plugin = repr(plugin),
    )

def _has_flutter_plugin_attr(tail, attr_name):
    """Whether a `flutter_plugin(...)` call block already sets `attr_name`."""
    call_attrs = tail.partition("\n)")[0]
    for line in call_attrs.split("\n"):
        stripped = line.lstrip()
        if stripped.startswith(attr_name + " ") or stripped.startswith(attr_name + "="):
            return True
    return False

def _with_ios_swiftpm_notice(content, plugin, hub_name):
    """Wire a `flutter_ios_swiftpm_notice` target into the spoke's `flutter_plugin` `ios_libs`."""
    for target_name in (plugin, "_flutter_info"):
        marker = 'flutter_plugin(\n    name = "{name}",\n'.format(name = target_name)
        head, sep, tail = content.partition(marker)
        if not sep:
            continue
        if _has_flutter_plugin_attr(tail, "ios_libs"):
            return content
        attr = """    ios_libs = select({{
        "@platforms//os:ios": [":_{name}__ios_swiftpm_notice"],
        "@rules_flutter//flutter/private/settings:plugins_from_model_on": [],
        "//conditions:default": [],
    }}),
""".format(name = plugin)
        target = """
flutter_ios_swiftpm_notice(
    name = "_{name}__ios_swiftpm_notice",
    hub_name = {hub_name},
    plugin = {plugin},
    tags = ["manual"],
    visibility = ["//visibility:private"],
)
""".format(
            name = plugin,
            hub_name = starlark_string_literal(hub_name),
            plugin = starlark_string_literal(plugin),
        )
        return (
            'load("@rules_flutter//flutter/private:flutter_ios_swiftpm_notice.bzl", "flutter_ios_swiftpm_notice")\n' +
            head + sep + attr + tail + target
        )
    return content

def _with_macos_missing_pods(content, plugin, pods):
    """Wire a `flutter_macos_missing_pods` target into the spoke's `flutter_plugin` `macos_libs`.

    The app's aggregator fails with it, and only for a plugin it links: a
    failing dependency of the plugin's library would also stop an app that
    names the plugin in `exclude_plugins` or `runner_provided_plugins`.
    """
    for target_name in (plugin, "_flutter_info"):
        marker = 'flutter_plugin(\n    name = "{name}",\n'.format(name = target_name)
        head, sep, tail = content.partition(marker)
        if not sep:
            continue
        if _has_flutter_plugin_attr(tail, "macos_libs"):
            return content
        attr = """    macos_libs = select({{
        "@platforms//os:macos": [":_{name}__macos_missing_pods"],
        "//conditions:default": [],
    }}),
""".format(name = plugin)
        target = """
flutter_macos_missing_pods(
    name = "_{name}__macos_missing_pods",
    plugin = {plugin},
    pods = [{pods}],
    tags = ["manual"],
    visibility = ["//visibility:private"],
)
""".format(
            name = plugin,
            plugin = starlark_string_literal(plugin),
            pods = ", ".join([starlark_string_literal(pod) for pod in pods]),
        )
        return (
            'load("@rules_flutter//flutter/private:flutter_macos_missing_pods.bzl", "flutter_macos_missing_pods")\n' +
            head + sep + attr + tail + target
        )
    return content

def apply_apple_native_deps(ctx, plugin, apple, content, own = None):
    """Wire a plugin's podspec link settings, SwiftPM products and local targets into its BUILD.

    A podspec or `Package.swift` the readers refuse does not fail the fetch:
    the refused platform's library targets fail analysis instead
    (`unbuildable_apple_content`), so only an Apple build needs that side to
    be readable. A platform whose podspec is refused is refused with the
    podspec's reason, and its native dependencies are not resolved.

    Args:
        ctx: The spoke's repository context.
        plugin: The pub plugin name.
        apple: The `detect_apple_plugin_sources` struct.
        content: The rendered spoke BUILD content.
        own: Optional `swiftpm_own_plan` struct carrying `binary_labels` and `binary_error`.

    Returns:
        The BUILD content with both kinds of Apple dependency wired in.
    """
    apple = with_apple_podspecs(ctx, plugin, apple)
    errors = {}
    for platform in ("macos", "ios"):
        refusal = getattr(apple, platform + "_podspec_error", None)
        if refusal:
            apple_refused(errors, platform, refusal)
    has_swiftpm_model = getattr(ctx.attr, "has_swiftpm_model", False)
    has_plugin_native_deps = bool(getattr(ctx.attr, "plugin_native_deps", None))
    has_ios_manifest = _has_ios_swiftpm_manifest(ctx, plugin) if apple.ios_srcs else False
    binary_plan = own if own != None else swiftpm_own_binary_plan(ctx, plugin)
    if "ios" not in errors and binary_plan.binary_error:
        apple_refused(errors, "ios", binary_plan.binary_error)
    ios_binary_labels = {} if "ios" in errors else binary_plan.binary_labels
    if "macos" not in errors and apple.macos_srcs:
        macos_binary_plan = swiftpm_own_binary_plan(ctx, plugin, platform = "macos")
        if macos_binary_plan.binary_error:
            apple_refused(errors, "macos", macos_binary_plan.binary_error)
    if (
        "ios" not in errors and
        has_swiftpm_model and
        not has_plugin_native_deps and
        apple.ios_srcs and
        not has_ios_manifest
    ):
        ios_podspec = getattr(apple, "ios_podspec", None)
        pod_deps = getattr(ios_podspec, "dependencies", []) if ios_podspec else []
        if pod_deps:
            apple_refused(errors, "ios", _pods_only_swiftpm_error(plugin, pod_deps))
    content = splice_apple_podspec_link_settings(content, plugin, apple)
    reachable = _apple_without(apple, list(errors))
    swiftpm = detect_apple_swiftpm_deps(ctx, plugin, reachable, errors)
    local = detect_apple_local_targets(ctx, plugin, reachable, errors, swiftpm, ios_binary_labels = ios_binary_labels)
    ios_swiftpm_labels = [] if "ios" in errors else swiftpm.ios
    content = with_apple_swiftpm_deps(
        content,
        plugin,
        [] if "macos" in errors else swiftpm.macos,
        ios_swiftpm_labels,
    )
    empty = struct(ok = True, error = "", text = "", labels = [], binary_deps = [], has_binaries = False)
    content = with_apple_local_targets(content, plugin, "macos", empty if "macos" in errors else local.macos)
    ios_local = empty if "ios" in errors else local.ios
    content = with_apple_local_targets(content, plugin, "ios", ios_local)
    if getattr(ios_local, "has_binaries", False):
        content = with_apple_resource_libs(content, plugin, "ios")

    # In mixed mode (`flutter.pub(swiftpm_model = ...)` + `apple_model.pin(swiftpm_model = ...)`),
    # CocoaPods skips every plugin with an iOS/Darwin `Package.swift`, even when it has no
    # external SwiftPM product dependencies (only `FlutterFramework`). Keep its spoke library
    # and privacy manifest under `plugins_from_model` so `@apple_model` apps still link it.
    if "ios" not in errors and has_swiftpm_model and has_ios_manifest:
        content = keep_apple_own_ios_library(content)
    if errors:
        ctx.file("apple_unbuildable.bzl", unbuildable_apple_bzl(tool_configuration_public(getattr(native, "bazel_version", ""))))
    content = unbuildable_apple_content(content, plugin, errors)
    has_model_ios_deps = bool([label for label in ios_swiftpm_labels if swiftpm_is_model_label(label)])
    if (
        "ios" not in errors and
        not has_swiftpm_model and
        not has_model_ios_deps and
        not has_plugin_native_deps and
        apple.ios_srcs and
        has_ios_manifest
    ):
        content = _with_ios_swiftpm_notice(content, plugin, getattr(ctx.attr, "hub_name", ""))
    missing_pods = missing_macos_pods(ctx, plugin, apple) if "macos" not in errors else []
    if missing_pods:
        content = _with_macos_missing_pods(content, plugin, missing_pods)
    return content

def with_apple_local_targets(content, plugin, platform, rendered):
    """Splice one platform's local libraries into the rendered spoke BUILD.

    Args:
        content: The rendered spoke BUILD content.
        plugin: The pub plugin name.
        platform: `"ios"` or `"macos"`.
        rendered: The platform's `render_local_target_blocks` result.

    Returns:
        The patched BUILD content.
    """
    return _with_apple_local_targets(content, plugin, platform, rendered)
