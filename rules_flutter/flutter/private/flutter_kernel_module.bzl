"""Modular Flutter kernel compilation for `flutter_test` dependencies and entrypoints.

Compiles each `DartInfo` dependency target in a `flutter_test` closure once into
a `<name>.flutter.kmod` directory against Flutter's patched `platform_strong.dill`
(`--target flutter`), then links the entry module and reachable dependency
modules with `DartKernelLink`.

Uses a distinct provider (`FlutterKernelModuleInfo`) and directory suffix
(`.flutter.kmod`) so the aspect can run over `dart_library` targets alongside
`dart_library`'s own VM `DartKernelInfo` (`<name>.kmod`) without provider or
output-path collisions.

A debug web application's modules are made by the same code, with the front end's
target `dartdevc`, the web SDK's outline of the `dart:` libraries and JavaScript
in place of kernels: `<name>.flutter.web.jsmod` (`flutter_web_module_aspect`).
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_dart//dart:providers.bzl", "DartInfo", "DartKernelInfo")
load(
    "@rules_dart//dart:utils.bzl",
    "collect_packages",
    "derive_lib_root",
)

# buildifier: disable=bzl-visibility
load(
    "@rules_dart//dart/internal:utils.bzl",
    "EXECUTABLE_DEFINES_ATTRS",
    "KERNEL_MODULE_ATTRS",
    "MODULAR_KERNEL_TOOLCHAINS",
    "add_library_digest_args",
    "add_module_source_args",
    "add_package_records",
    "collect_native_assets",
    "declare_library_digests",
    "dep_library_digests",
    "duplicated_source_message",
    "duplicated_source_owners",
    "entry_point_library",
    "entry_sources_from_library",
    "kernel_link_action",
    "kernel_mnemonic",
    "kernel_package_config",
    "kernel_packages_consistent",
    "kernel_worker_startup_args",
    "library_module_source",
    "no_kernel_module",
    "owned_package_records",
    "package_of_source",
    "shared_source_scan_needed",
    "writable_home_env",
    "write_closure_file",
    _DART_MODULAR_KERNEL_ATTRS = "MODULAR_KERNEL_ATTRS",
)
load(
    "//flutter/private:app_entrypoint.bzl",
    "AGENT_DIR",
    "APP_SCHEME",
    "app_main_location",
    "app_main_package_uri",
    "app_scheme_location",
    "app_scheme_rel_path",
    "fail_conflicting_inputs",
    "package_lib_prefix",
    "synthesize_app_package",
)
load("//flutter/private:constants.bzl", "APP_ENV_KEYS")
load(
    "//flutter/private:flutter_defines_files.bzl",
    "WEB_DEBUG_COMPILER_ATTR",
    "defines_transition",
    "effective_flavor",
    "entry_dart_env",
    "module_dart_env",
    "sdk_dart_defines",
)
load(
    "//flutter/private:flutter_kernel_tools.bzl",
    "flutter_kernel_tools_for",
    "no_flutter_module_compiler_error",
    "required_flutter_kernel_tools",
)
load(
    "//flutter/private:flutter_pub_package_helpers.bzl",
    "LIBRARY_DIGESTS_FEATURE",
)
load(
    "//flutter/private:flutter_test_common.bzl",
    "flutter_test_bootstrap_action",
)

visibility(["//flutter/..."])

FlutterKernelModuleInfo = provider(
    doc = "Modular Flutter kernel info for a DartInfo target.",
    fields = {
        "kernel_info": "DartKernelInfo compiled for the Flutter target and patched SDK.",
        "flutter_tracked": "Whether the closure's SDK `flutter` module compiled with `--track-widget-creation`, or None when the closure has no `flutter`.",
        "test_snapshot": "File or None: directory holding the snapshot of `base_dill` (with `platform_kernel_dill`), or None.",
        "registrant_twins": "Deprecated: always None; package:flutter now compiles once with the registrant define.",
        "recipes": "An application's debug modules only: a postorder depset of the closure's module recipes, " +
                   "from which the application fixes each module up for its flavour (`flavour_module_kernels`).",
        "recipe_id": "The id of this target's recipe in `recipes`, or None.",
        "root_anchors": "list[File]: one outline `File` for each output folder of the closure that is not the one of this module's own `koutline`; for a header-only module (`koutline == None`) for each folder. Empty for a compiled module whose closure lies in one folder.",
        "transitive_source_texts": "depset[File]: the source texts of the closure's modules (`kernel_link_action`'s `texts`); empty when they hold none or carry their own.",
        "dep_part": "struct or None: The shared part (`part` or `dep_part`) with the most sources among this library's direct dependencies built in the same configuration. None when both `//flutter:flutter_test_part` and `@rules_dart//dart:shared_test_part` are off, on Windows, for `package:test` or a `package:flutter_test` base package, or when no direct dependency has one in this configuration. Optional: read with `getattr(..., None)`.",
    },
)

def module_deps_of(ctx):
    """The dependency Targets a program's debug modules come from.

    `flutter_application` and a tracked `flutter_test` compile their modules on
    `module_deps`, `deps` on the edge of `app_modules_transition` or
    `test_modules_transition`; an untracked `flutter_test` on
    `untracked_module_deps`; every other program on `deps`.

    Args:
      ctx: The rule context.

    Returns:
      The list of Targets.
    """
    deps = getattr(ctx.attr, "module_deps", None) or getattr(ctx.attr, "untracked_module_deps", None) or ctx.attr.deps
    return deps[0][ModuleEdgeInfo].deps if deps and ModuleEdgeInfo in deps[0] else deps

# The debug build's constant registrant URI: `package:flutter/src/dart_plugin_registrant.dart` reads it,
# and only a program with a registrant imports that library, so the SDK `flutter` module always carries it.
_REGISTRANT_DEFINE = "flutter.dart_plugin_registrant=%s:///%s/plugin_registrant.dart" % (APP_SCHEME, AGENT_DIR)

MODULAR_KERNEL_ATTRS = _DART_MODULAR_KERNEL_ATTRS | {
    "_extra_dart_defines": attr.label(
        doc = "The //flutter:extra_dart_defines build setting, appended after the target's own `defines`.",
        default = Label("//flutter:extra_dart_defines"),
        providers = [BuildSettingInfo],
    ),
}

# Whether every module of the closure compiles with `--track-widget-creation`, as an aspect parameter: Bazel reads it
# from the attribute of the same name of the rule, and takes no `select()` there. An attribute of its own, so that a
# `flutter_test` that follows `//flutter:test_track_widget_creation` need not claim a `track_widget_creation`.
TRACK_WIDGET_CREATION_FLAG = "--track-widget-creation"
_TRACK_ATTR = {"tracks_modules": attr.bool(doc = "Whether the modules track widget creation.", default = False)}

# The same attribute for the rules whose `track_widget_creation` says it (their initializers set it).
TRACKS_MODULES_ATTR = attr.bool(
    doc = "Set to `track_widget_creation` by the rule; leave it unset. The parameter of the module aspect.",
    default = True,
)

ModuleEdgeInfo = provider(
    doc = "What the module aspects say of a `flutter_test_deps` target: the dependencies it stands for.",
    fields = {"deps": "list[Target]: its `deps`, with the providers of the aspect."},
)
_DEBUG_MODULES_ATTR = {
    "_debug_modules": attr.label(
        doc = "The private debug_modules setting: false on the edges of an application that compiles no module.",
        default = Label("//flutter/private/settings:debug_modules"),
        providers = [BuildSettingInfo],
    ),
}

# Present on the aspect whose modules are a web application's: what they compile against.
_WEB_MODULES_ATTR = {
    "_web_debug_compiler": WEB_DEBUG_COMPILER_ATTR,
    "_web_platform_dill": attr.label(
        doc = "The outline of the web's `dart:` libraries, `dart:ui` among them.",
        default = Label("@flutter_web_sdk//:web-sdk/kernel/ddc_outline.dill"),
        allow_single_file = True,
        cfg = "exec",
    ),
    "_web_module_pack": attr.label(
        doc = "The pack of `package:flutter` compiled in advance for the web: no file where no web application compiles modules.",
        default = Label("//flutter/private:web_module_pack"),
        allow_files = True,
    ),
}
_EMBED_SOURCES_ATTR = {
    "_embed_sources": attr.label(
        doc = "The //flutter:embed_sources build setting: whether debug modules embed dependency source text.",
        default = Label("//flutter:embed_sources"),
        providers = [BuildSettingInfo],
    ),
}

def _no_flutter_kernel_module(reason = None):
    """The provider of a target that compiles no module, saying why (`DartKernelInfo.not_modular`)."""
    empty = no_kernel_module(reason)
    return [FlutterKernelModuleInfo(kernel_info = empty, test_snapshot = None, registrant_twins = None, root_anchors = [], dep_part = None)]

def _own_package_record(info):
    """Returns the `DartPackageInfo` for the package a `DartInfo` itself owns.

    Reads the records the target itself contributes (`owned_package_records`),
    which `transitive_packages` carries first, so the answer is the one a walk
    of the closure finds, without the walk.
    """
    if not info.package_name:
        return None
    for pkg in owned_package_records(info):
        if pkg.package_name == info.package_name and pkg.lib_root == info.lib_root:
            return pkg
    return None

def _root_name(lib_root):
    """How a message names a package root: its directory, or the workspace root."""
    return "`%s`" % lib_root if lib_root else "the workspace root"

def _brought_by(lib_root, owner, find_owner):
    """Names the target that brings a root in, asking `find_owner` when the record came without one."""
    if owner == None and find_owner != None:
        owner = find_owner(lib_root)
    return ("from %s" % owner) if owner != None else "from no target that lists a source under it"

def _two_roots_reason(pairs, find_owner = None):
    """Why package records cannot share one package config, naming who brings each root in; None when they can.

    A package config names one root per package and at most one package at the
    workspace root, so the answer is the one `kernel_packages_consistent` gives.
    This is the message for when it says no: the package, its roots, and for
    each root the label of a target that brings it in, so the conflict can be
    fixed without bisecting the closure. Only a failing check asks for it.

    Args:
      pairs: `(DartPackageInfo, owner)` pairs: a record and the label of a
        target that brings it in, or None when the caller does not know it.
      find_owner: Optional function from a `lib_root` to the label of a target
        owning a source under it, or None; asked for a root with no owner.

    Returns:
      The reason string, or None when the records fit one package config.
    """
    roots = {}
    at_root = {}
    for pkg, owner in pairs:
        by_root = roots.setdefault(pkg.package_name, {})
        if by_root.get(pkg.lib_root) == None:
            by_root[pkg.lib_root] = owner
        if not pkg.lib_root and at_root.get(pkg.package_name) == None:
            at_root[pkg.package_name] = owner

    for name, by_root in roots.items():
        if len(by_root) > 1:
            return "package `%s` has %d roots: %s. A package config names one root per package: put every library of `%s` under one root" % (
                name,
                len(by_root),
                "; ".join(["%s, %s" % (_root_name(root), _brought_by(root, owner, find_owner)) for root, owner in by_root.items()]),
                name,
            )
    if len(at_root) > 1:
        return "%d packages sit at the workspace root: %s. A package config names one package there: give all but one a directory of its own" % (
            len(at_root),
            "; ".join(["`%s`, %s" % (name, _brought_by("", owner, find_owner)) for name, owner in at_root.items()]),
        )
    return None

def _root_owner(owned, lib_root):
    """The label of the first `owned` entry with a library source under `lib_root`, or None."""
    prefix = lib_root + "/lib/" if lib_root else "lib/"
    for label, path in owned:
        if path.startswith(prefix):
            return label
    return None

def _direct_records_reason(label, own_records, rule_deps):
    """Why the target's own record does not join its direct dependencies' records, or None.

    A package config names one root per package and at most one root package.
    This checks the target's own record and each direct dependency's own
    records against each other, which is constant work in the direct edge;
    a conflict deeper down is reported by the dependency that meets it, and a
    conflict between two branches by the program, which checks its whole
    closure once (`flutter_module_tools`). rules_dart's library modules do the
    same (`lib_owns_compatible`).
    """
    pairs = [(pkg, str(label)) for pkg in own_records]
    for dep in rule_deps:
        if type(dep) == "Target" and DartInfo in dep:
            pairs.extend([(pkg, str(dep.label)) for pkg in owned_package_records(dep[DartInfo])])
    if kernel_packages_consistent([pkg for pkg, _ in pairs]):
        return None
    return _two_roots_reason(pairs) or "one package has two roots, or two packages sit at the workspace root"

def _is_manual(ctx):
    if ctx.label.package.startswith("flutter/tests"):
        return True
    tags = getattr(ctx.attr, "tags", None)
    if tags == None and hasattr(ctx, "rule"):
        tags = getattr(ctx.rule.attr, "tags", None)
    return tags != None and "manual" in tags

def _dedup_module_sources(sources):
    """Deduplicates `struct(uri, file)` entries by `uri`, preferring generated files over source files, as `_module_roots` orders the roots."""
    by_uri = {}
    order = []
    for s in sources:
        prev = by_uri.get(s.uri)
        if prev == None:
            by_uri[s.uri] = s
            order.append(s.uri)
        elif prev.file != None and s.file != None and prev.file.is_source and not s.file.is_source:
            by_uri[s.uri] = s
    return [by_uri[u] for u in order]

def _note_module_input(ctx, seen, f):
    """Records `f` under its `APP_SCHEME` path; a generated file wins over a source there.

    Two generated files at one path fail: no root order can serve both.
    """
    rel = app_scheme_rel_path(f)
    prev = seen.get(rel)
    if prev == None or prev == f:
        seen[rel] = f
        return
    if not prev.is_source and not f.is_source:
        fail_conflicting_inputs(ctx, rel, prev, f)
    if prev.is_source and not f.is_source:
        seen[rel] = f

def _module_roots(ctx, files):
    """The `--multi-root` directories the compile reads `files` in place from.

    Each file sits under `APP_SCHEME` at its workspace-relative path
    (`app_scheme_location`); its root is the exec root for a source file and
    its output directory for a generated one. Generated roots come first, so a
    generated file shadows a source at the same path, and the exec root comes
    last. The module compiler serves only the files the request declares
    (`--input-source`), so mounting a root exposes no undeclared file.

    Args:
        ctx: The rule or aspect context, for messages.
        files: The Files the compile reads, the target's own (bounded).

    Returns:
        `(gen_files, has_source)` where `gen_files` has one generated `File` per
        distinct `APP_SCHEME` output directory (passed via `map_each` so path
        mapping rewrites each directory) and `has_source` is True when any
        source file is read from `.`.
    """
    seen = {}
    for f in files:
        if f == None or f.is_directory:
            continue
        _note_module_input(ctx, seen, f)
    generated = {}
    source = False
    for f in seen.values():
        if f.is_source:
            source = True
        else:
            root = app_scheme_location(f).root
            if root not in generated:
                generated[root] = f
    return generated.values(), source

def _app_scheme_root(f):
    return app_scheme_location(f).root

def _dirname(f):
    return f.dirname

def _kernel_module_inputs(ctx, sources, output, extra_inputs, packages, scheme):
    """Dedups sources and names what the compile reads; returns `(sources, package_config, roots, records)`.

    The sources are read in place, through the roots `_module_roots` gives,
    so no action stages them. `packages` is either a record list (an entry
    module: its program flattened the closure once and the config is written
    here) or an `(own_records, transitive)` pair (a library module: the module
    compiler writes the config from `--record` arguments, expanded from the
    depset when the action runs). `records` is that pair, or None.
    """

    # Every file, before the dedup below keeps one per URI: `_module_roots` refuses two generated ones at one path.
    # An entry point a dependency module defines has no file here.
    read = [s.file for s in sources if s.file != None]
    sources = _dedup_module_sources(sources)
    package_config = ctx.actions.declare_file(output.basename + ".package_config.json", sibling = output)
    records = packages if type(packages) == "tuple" else None
    if records == None:
        ctx.actions.write(
            output = package_config,
            content = kernel_package_config(packages, scheme = scheme),
        )

    if extra_inputs != None:
        # lint-allow: depset-flatten terminal: an entry's cross-package sources (empty unless a package is split), once per program
        read = read + extra_inputs.to_list()
    return sources, package_config, _module_roots(ctx, read), records

def _kernel_module_base_args(ctx, package_config, roots, records, platform, options, defines):
    """The module compiler flags naming the target, the platform and the defines.

    Args:
        ctx: The rule or aspect context.
        package_config: The `--packages-file` package config File.
        roots: The `--multi-root` directories from `_module_roots`.
        records: An `(own_records, transitive)` pair the compiler writes the
            package config from, or None when it is written at analysis.
        platform: The platform `.dill` File the module compiles against.
        options: struct with the compile options: `target`, `scheme`,
            `define_file` and `extra_frontend_flags`.
        defines: The `NAME=value` defines, unless the closure file holds them.
    """
    args = ctx.actions.args()
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")

    args.add("--target", options.target)
    args.add("--dart-sdk-summary", platform)
    args.add("--packages-file", package_config)
    if records != None:
        add_package_records(args, records)
    gen_files, has_source = roots
    args.add_all(gen_files, before_each = "--multi-root", map_each = _app_scheme_root, expand_directories = False)
    if has_source:
        args.add_all(["."], before_each = "--multi-root")
    args.add("--multi-root-scheme", options.scheme)

    # The defines file first: a `-D` of the same key (the target's own defines, the global flag) wins, as in the
    # whole-program compile. The module compiler takes the defines as a map, so a value keeps its commas.
    # Several files are read in order, and a later file's key wins.
    args.add_all(_define_files(options), before_each = "--define-file")
    args.add_all(defines, format_each = "-D%s")
    if getattr(options, "embed_sources", False):
        args.add("--embed-sources")
    args.add_all(options.extra_frontend_flags)
    env_keys = getattr(options, "env_keys", None)
    if env_keys != None:
        args.add("--check-env-keys")
        args.add_all(env_keys, before_each = "--env-key")
        target_label = getattr(options, "target_label", "")
        if target_label:
            args.add("--target-label", target_label)
    return args

def _kernel_module_source_args(args, module, excluded, unused_inputs_list, options, closure_file = None, closure_root = None):
    """Append the per-source and output flags to the module compiler args.

    Args:
        args: The module compiler args object to append to.
        module: struct with the per-module data: `sources`, `dep_kmods`,
            `output`, `koutline`, `extra_inputs` and, optionally,
            `dep_library_digests` and `library_digests`.
        excluded: The sidecar File listing the sources left out (`--excluded-output`).
        unused_inputs_list: The unused-inputs list File, or None.
        options: struct with the compile options (`droppable`).
        closure_file: The `write_closure_file` File naming the outlines and
            transitive records, or None.
        closure_root: List of unique root representative `File`s (direct
            dependencies' outputs, or `[closure_file]` as fallback) to pass as
            `--closure-root` so `=<st>|<kind>|<rel>` entries in `closure_file`
            resolve across config transitions, or None.
    """
    if closure_file != None:
        args.add("--closure-file", closure_file)
        if closure_root:
            # Pass only the direct dependencies' unique roots (or the closure
            # file's root as fallback), never `module.dep_kmods`: a transitive
            # depset in `args` changes the action key when a leaf dep is added,
            # defeating `unused_inputs_list`.
            args.add_all(closure_root, before_each = "--closure-root", map_each = _root_path, expand_directories = False)
    else:
        args.add_all(module.dep_kmods, before_each = "--input-kmod", expand_directories = False)
    add_module_source_args(args, module.sources, unused_inputs_list != None)

    # Directories/files passed directly as Files so Bazel's path mapping maps them.
    args.add_all([module.output], before_each = "--output", expand_directories = False)
    if module.koutline != None:
        args.add_all([module.koutline], before_each = "--output-outline", expand_directories = False)
        if getattr(module, "closed_outline", False) == "static":
            args.add("--static-outline")
        elif getattr(module, "closed_outline", False):
            args.add("--write-closure")

    args.add("--excluded-output", excluded)
    if getattr(module, "texts", None) != None:
        args.add("--output-texts", module.texts)
    if unused_inputs_list != None:
        args.add("--unused-inputs-list", unused_inputs_list)
    add_library_digest_args(
        args,
        _dep_digests(module, unused_inputs_list),
        getattr(module, "library_digests", None),
    )
    if not options.droppable:
        args.add("--no-drop")
    if getattr(options, "native_assets", None) != None:
        args.add("--native-assets", options.native_assets)
    if module.extra_inputs:
        args.add_all(module.extra_inputs, before_each = "--input-source")

def _dep_digests(module, unused_inputs_list):
    """The dependency library digests the compile reads: when writing unused inputs or fixing up a flavour."""
    if unused_inputs_list != None or getattr(module, "fixup", None) != None:
        return getattr(module, "dep_library_digests", ())
    return ()

def _optional_kernel_outputs(module, unused_inputs_list):
    """The unused-inputs list, the outline and the library digests, for those the module declares."""
    outputs = [unused_inputs_list] if unused_inputs_list != None else []
    library_digests = getattr(module, "library_digests", None)
    return outputs + ([module.koutline] if module.koutline != None else []) + (library_digests.files if library_digests != None else [])

def _publish_outline(ctx, raw, published):
    """Registers the action that publishes a module's outline as the directory dependants declare.

    A body edit rewrites the outline with the bytes it had, and the module's `.kmod` with new ones. A dependant reads
    an output through the action that wrote it, so with the outline written by the compile every module above would be
    evaluated again. The published directory is written by an action of its own, a symlink to the raw directory: its
    value is the raw directory's contents, so equal bytes are expected to leave it, and nothing above it, changed. That
    is not measured for the symlink: the action-cache hit and the Skyframe change pruning were measured for the copy it
    replaces. The same action rules_dart registers for a library (`publish_outline` in `dart/private/dart_kernel.bzl`,
    which a private visibility keeps from being loaded here).

    Bazel makes the symlink itself, with no spawn: no shell, no tool and no toolchain, so no spawn strategy has to run
    it, and the sandboxes (`--spawn_strategy=sandboxed`, the strict hermetic Linux one with no /bin) never see it.

    Args:
        ctx: The rule or aspect context.
        raw: The directory File the module compile writes its outline to.
        published: The directory File to publish it as: what dependants name as `--input-kmod`.
    """
    ctx.actions.symlink(
        output = published,
        target_file = raw,
        progress_message = "Publishing Flutter outline %s" % published.short_path,
    )

def _declare_outline(ctx, stem, label):
    """Declares a module's published outline and, for workspace modules, its raw compile output."""
    koutline = ctx.actions.declare_directory(stem + ".koutline")
    raw = None if label.workspace_name else ctx.actions.declare_directory(stem + ".koutline.raw")
    return koutline, raw

publish_outline = _publish_outline

def _closed_outlines(ctx):
    """Whether library modules write and read closed outlines (`//dart:closed_outlines`, rules_dart 0.43.0 or newer).

    A rules_dart without the flag has no `_closed_outlines` attribute on the module aspects, so this is False there.

    Args:
        ctx: The aspect context.

    Returns:
        The flag's value.
    """
    flag = getattr(ctx.attr, "_closed_outlines", None)
    return flag != None and flag[BuildSettingInfo].value

def _field_or(k, name, fallback):
    """`k.<name>` when the provider carries the field (even an empty depset), else `fallback`.

    A missing field (a module written without closed outlines, or by a rules_dart without the flag) means "declare the whole closure"; an empty depset is a real value. Depset truthiness would conflate them, so the test is `!= None`.

    Args:
        k: A `DartKernelInfo`.
        name: The field name.
        fallback: What a missing field stands for.

    Returns:
        The field or `fallback`.
    """
    value = getattr(k, name, None)
    return fallback if value == None else value

def closed_dep_outline_inputs(dep_kernels, static = False):
    """What a module declares as `--input-kmod` with closed outlines.

    A closed module declares each dependency's `outline_inputs` (a dependency without them, written without closed outlines, contributes its whole outline closure) and the external modules its dependencies reach in full (`static_outlines`). A `static` module, which is external and carried by no outline, declares every outline of its closure as without the flag.

    Args:
        dep_kernels: The `DartKernelInfo` of the direct dependencies.
        static: Whether the module being compiled is an external one.

    Returns:
        A postorder depset of outline directories.
    """
    if static:
        return depset(order = "postorder", transitive = [k.transitive_koutlines for k in dep_kernels])
    return depset(
        order = "postorder",
        transitive = [_field_or(k, "outline_inputs", k.transitive_koutlines) for k in dep_kernels] +
                     [_field_or(k, "static_outlines", depset()) for k in dep_kernels],
    )

def closed_dep_static_outlines(dep_kernels):
    """The external modules the dependencies reach, which every dependant declares in full.

    Args:
        dep_kernels: The `DartKernelInfo` of the direct dependencies.

    Returns:
        A postorder depset of outline directories.
    """
    return depset(
        order = "postorder",
        transitive = [_field_or(k, "static_outlines", depset()) for k in dep_kernels],
    )

_SHARED_TEST_PART_MIN = 64

# The targets in `package:flutter_test`'s seeded base dill (`flutter_test.flutter_base.keys`), by name. A package that
# is several targets is there with each of them: `flutter_app_env` is a part of `package:flutter`.
# `shared_test_part_test` checks that part, and `e2e/shared_test_part` the whole list against the built keys.
_FLUTTER_TEST_BASE_PACKAGES = {
    "async": True,
    "boolean_selector": True,
    "characters": True,
    "clock": True,
    "collection": True,
    "fake_async": True,
    "flutter": True,
    "flutter_app_env": True,
    "flutter_test": True,
    "leak_tracker": True,
    "leak_tracker_flutter_testing": True,
    "leak_tracker_testing": True,
    "matcher": True,
    "material_color_utilities": True,
    "meta": True,
    "path": True,
    "source_span": True,
    "stack_trace": True,
    "stream_channel": True,
    "string_scanner": True,
    "term_glyph": True,
    "test_api": True,
    "vector_math": True,
    "vm_service": True,
}

def _shared_test_part_enabled(ctx):
    """Whether `//flutter:flutter_test_part` or `@rules_dart//dart:shared_test_part` is enabled."""
    flutter_flag = getattr(ctx.attr, "_flutter_test_part", None)
    dart_flag = getattr(ctx.attr, "_shared_test_part", None)
    return (flutter_flag != None and flutter_flag[BuildSettingInfo].value) or (
        dart_flag != None and dart_flag[BuildSettingInfo].value
    )

def _is_windows_target(ctx):
    windows = getattr(ctx.attr, "_windows_constraint", None)
    return windows != None and ctx.target_platform_has_constraint(windows[platform_common.ConstraintValueInfo])

def _no_shared_part_package(package_name):
    """Whether `package_name` neither creates nor passes on a shared test part."""
    return package_name == "test" or package_name in _FLUTTER_TEST_BASE_PACKAGES

def _best_part(root, dep_infos, fields):
    best = None
    for info in dep_infos:
        for field in fields:
            part = getattr(info, "dep_part", None) if field == "dep_part" else getattr(info.kernel_info, "part", None)
            if part == None:
                continue

            # Never use a part of another configuration than the modules': under path mapping both
            # have one path and the wrong one would be used silently.
            if part.dill.root.path != root:
                continue
            if best == None or part.src_count > best.src_count:
                best = part
    return best

def _best_dep_part(ctx, dep_infos):
    """The shared part with the most sources among direct deps' `kernel_info.part` and `dep_part` in `ctx`'s configuration."""
    if not _shared_test_part_enabled(ctx) or _is_windows_target(ctx):
        return None
    return _best_part(ctx.bin_dir.path, dep_infos, ("part", "dep_part"))

def _shared_test_part(ctx, dep_infos, defines = ()):
    """The shared part for a test: best direct `kernel_info.part`, or best `dep_part` when none.

    It comes from the configuration of the test's modules, which is not the test's own with `-c opt` or `-c dbg`. A test
    with `defines` of its own takes only a part of the test's configuration: its modules serve few other tests.
    """
    if not _shared_test_part_enabled(ctx) or _is_windows_target(ctx):
        return None
    texts = getattr(ctx.attr, "_embed_test_sources", None)
    if texts != None and texts[BuildSettingInfo].value and _closure_texts(dep_infos):
        return None  # a part holds no source text: a test or group that asks for it keeps its whole program
    roots = {} if defines else {_root_path(f): True for f in direct_dep_root_files(dep_infos)}
    root = roots.keys()[0] if len(roots) == 1 else ctx.bin_dir.path
    direct = _best_part(root, dep_infos, ("part",))
    if direct != None:
        return direct
    return _best_part(root, dep_infos, ("dep_part",))

best_dep_part = _best_dep_part
shared_test_part = _shared_test_part

def _closed_outline_fields(outline_inputs, static_outlines = None):
    """The `DartKernelInfo` fields for closed outlines: only a closed module sets them, as rules_dart older than 0.43.0 has none."""
    fields = {}
    if outline_inputs != None:
        fields["outline_inputs"] = outline_inputs
    if static_outlines != None:
        fields["static_outlines"] = static_outlines
    return fields

def _add_fixup_args(args, fixup):
    """Appends a per-flavour fix-up's flags (`flavour_module_kernels`) to `args`.

    The module's shared outputs, its marker, each dependency module's flavour outline, marker and shared outline,
    and the shared digests of each whose digests are inputs.
    """
    shared = fixup.shared
    args.add("--fixup-of")
    args.add_all([shared.kmod, shared.koutline, shared.excluded, shared.unused, shared.env_record], expand_directories = False)
    if shared.library_digests != None:
        args.add_all(shared.library_digests.files[:1], map_each = _dirname)
    else:
        args.add("")
    args.add("--fixup-marker", fixup.marker)

    # lint-allow: depset-flatten terminal: flavour fix-up is an app-level terminal step and passes Files for path mapping
    for dep in fixup.deps.to_list():
        args.add("--fixup-dep")
        args.add_all([dep.outline, dep.marker, dep.shared_outline], expand_directories = False)
    for outline, shared_digests in fixup.dep_digests:
        args.add("--fixup-dep-digests")
        args.add_all([outline], expand_directories = False)
        args.add_all(shared_digests.files[:1], map_each = _dirname)

def flutter_kernel_module_action(ctx, tools, module, options):
    """Compiles one Flutter kernel module, reading its sources in place.

    Args:
      ctx: The rule or aspect context, used to declare outputs and register the action.
      tools: Kernel tool files (the SDK's module compiler, `dartaotruntime` and platform dill).
      module: struct with the per-module data: `sources` (structs with `uri`
        and `file` for the module's own Dart sources), `packages` (the
        `--packages-file` package config's records: a list written at
        analysis, or an `(own_records, transitive)` pair the compiler writes
        it from),
        `dep_kmods` (the outline directories of the modules it compiles
        against (`--input-kmod`)), `output` (the module output: a `.kmod`
        directory for libraries, entries otherwise), `koutline` (optional
        outline output receiving `--output-outline`), `extra_inputs`
        (optional additional input files, e.g. entry sources),
        `library_digests` (optional `declare_library_digests` struct: the
        digest of each of its libraries, written beside `koutline`) and
        `dep_library_digests` (optional `dep_library_digests` of its direct
        dependencies: with an unused-inputs list, the compile reads them and
        the list names the digest of each library of theirs it did not use).
      options: struct with the compile options: `defines` (the `-D`
        declarations of the compile), `define_file` (optional File of `-D`
        lines read before `defines`), `define_files` (optional list of more
        such Files, read after `define_file`), `droppable` (whether the module may
        leave out the libraries that do not compile for the target; an entry
        may not), `target` (the front end's target, `"flutter"` by default),
        `platform_dill` (platform kernel override; defaults to the
        toolchain's), `scheme` (package-config URI scheme for the module's
        sources), `extra_frontend_flags` (additional flags for the module
        compiler), `native_assets` (optional native-assets mapping an entry
        embeds) and `unused_inputs` (whether the compile writes its
        unused-inputs list — the declared inputs no compile of this action
        read — and takes it as the action's `unused_inputs_list`, so Bazel
        skips the action when only an unread input changed. True at every
        call site: each registers its action once (the aspect's evaluations
        of one target compute identical actions, which Bazel merges), as
        `dart_library`'s own module does in rules_dart. False registers the
        action with no list).

    Returns:
      The declared sidecar file listing the sources the module left out.
    """
    sources, package_config, roots, records = _kernel_module_inputs(
        ctx,
        module.sources,
        module.output,
        module.extra_inputs,
        module.packages,
        options.scheme,
    )
    platform = options.platform_dill if options.platform_dill != None else tools.platform_dill
    excluded = ctx.actions.declare_file(module.output.basename + ".vm_excluded.txt", sibling = module.output)
    if getattr(module, "unused_inputs_list", None) != None:
        # Declared by the caller, which hands it to the module's per-flavour fix-up.
        unused_inputs_list = module.unused_inputs_list
    elif options.unused_inputs:
        # Written by the module compiler alongside the module. Declared here, where
        # the one registering action is, so the declaration and the action
        # that generates the file can never part ways.
        unused_inputs_list = ctx.actions.declare_file(module.output.basename + ".unused_inputs", sibling = module.output)
    else:
        unused_inputs_list = None

    # What grows with the closure goes to a file the compile marks as unread, so
    # a module that joins the closure reruns nothing that does not read it.
    # Not for a per-flavour fix-up, whose arguments name its closure anyway.
    supports_closure_file = getattr(tools, "closure_file", True)
    supports_closure_defines = supports_closure_file and getattr(tools, "closure_defines", False)
    closure_file = None
    closure_root_files = getattr(module, "closure_root_files", ())
    closure_relative = supports_closure_file and getattr(tools, "closure_relative", False) and _short_names_are_exact(closure_root_files)
    if supports_closure_file and records != None and unused_inputs_list != None and not module.extra_inputs and getattr(module, "fixup", None) == None:
        if supports_closure_defines:
            closure_file = write_closure_file(
                ctx,
                module.output,
                module.dep_kmods,
                records[1],
                relative = closure_relative,
                defines = options.defines,
            )
        elif closure_relative:
            closure_file = write_closure_file(
                ctx,
                module.output,
                module.dep_kmods,
                records[1],
                relative = True,
            )
        else:
            # rules_dart 1.2.0's `write_closure_file` takes at most 4 arguments.
            closure_file = write_closure_file(
                ctx,
                module.output,
                module.dep_kmods,
                records[1],
            )
        records = (records[0], depset())

    args = _kernel_module_base_args(
        ctx = ctx,
        package_config = package_config,
        roots = roots,
        records = records,
        platform = platform,
        options = options,
        defines = [] if (closure_file != None and supports_closure_defines) else options.defines,
    )
    _kernel_module_source_args(
        args = args,
        module = module,
        excluded = excluded,
        unused_inputs_list = unused_inputs_list,
        options = options,
        closure_file = closure_file,
        closure_root = _closure_root_files(closure_file, closure_root_files) if (closure_file != None and closure_relative) else None,
    )
    env_record = getattr(module, "env_record", None)
    if env_record != None:
        args.add("--output-env-record", env_record)
    fixup = getattr(module, "fixup", None)
    if fixup != None:
        _add_fixup_args(args, fixup)

    # The compile reads each source where it is, and the module compiler reads
    # only the files the request declares (`--input-source`).
    direct_inputs = [platform] + [s.file for s in sources if s.file != None] + _define_files(options) + [
        f
        for f in [getattr(options, "native_assets", None)]
        if f != None
    ]

    # A config written at analysis is an input; one the compiler writes from `--record` is an output.
    if records == None:
        direct_inputs = [package_config] + direct_inputs
    config_outputs = [package_config] if records != None else []
    if closure_file != None:
        direct_inputs.append(closure_file)

    # The module compiler takes the module from the pack when the pack has this very request, else compiles.
    prebuilt_pack = getattr(module, "prebuilt_pack", None)
    if prebuilt_pack != None:
        args.add("--prebuilt-module", prebuilt_pack)
        direct_inputs.append(prebuilt_pack)
    pack_output = getattr(module, "pack_output", None)
    if pack_output != None:
        args.add("--pack-output", pack_output)

    mnemonic = kernel_mnemonic(module.sources)
    ctx.actions.run(
        # The module compiler of the Dart SDK inside Flutter, run by that SDK's `dartaotruntime`.
        executable = tools.dartaotruntime,
        # Uses the same startup args, environment and path-mapping support as
        # rules_dart's `kernel_module_action` so Dart and Flutter modules share
        # worker pools: `env` is part of the worker key.
        arguments = [kernel_worker_startup_args(ctx, tools.module_compiler, mnemonic), args],
        inputs = depset(
            direct = direct_inputs,
            transitive = [module.dep_kmods] + ([module.extra_inputs] if module.extra_inputs else []) +
                         [digests.inputs for digests in _dep_digests(module, unused_inputs_list)] +
                         ([fixup.inputs] if fixup != None else []),
        ),
        tools = [tools.dartaotruntime, tools.module_compiler],
        outputs = [module.output, excluded] + config_outputs + _optional_kernel_outputs(module, unused_inputs_list) +
                  ([env_record] if env_record != None else []) + ([fixup.marker] if fixup != None else []) +
                  ([pack_output] if pack_output != None else []) +
                  ([module.texts] if getattr(module, "texts", None) != None else []),
        unused_inputs_list = unused_inputs_list,
        mnemonic = mnemonic,
        progress_message = "Compiling Dart kernel module %s" % module.output.short_path,
        env = writable_home_env(tools.dartaotruntime),
        execution_requirements = {} if _is_manual(ctx) else {
            # lint-allow: worker-table these are the workers of rules_dart
            "supports-workers": "1",
            "requires-worker-protocol": "proto",
        } | ({} if closure_file != None and not closure_relative else {
            # Not where the closure file holds whole paths: Bazel maps no path inside a file.
            "supports-path-mapping": "1",
        }),
        toolchain = None,
    )
    return excluded

def _modular_gate_inputs(ctx, target):
    """The target's Dart metadata, its own records and sources, and its dependency list behind the modular-kernel gate.

    A `dart_library` merged over a pub dependency cycle (`members`) is one
    compilation unit: it owns every member's package record and every member's
    `.dart` files, as rules_dart's module of the same library does
    (`library_module_inputs`), and its `deps` are the edges leaving the cycle.
    """
    dart_info = target[DartInfo]
    rule_deps = getattr(ctx.rule.attr, "deps", [])
    if type(rule_deps) != "list":
        rule_deps = [rule_deps]
    own_record = _own_package_record(dart_info)
    members = getattr(ctx.rule.attr, "members", None) or []
    if members:
        own_records = list(owned_package_records(dart_info))
        own_srcs = [
            f
            for member in members
            # lint-allow: depset-flatten one cycle member's own files, once, as rules_dart's module of the library reads them
            for f in member[DefaultInfo].files.to_list()
            if f.extension == "dart"
        ]
    else:
        own_records = [own_record] if own_record != None else []
        own_srcs = getattr(ctx.rule.files, "srcs_dir", []) if getattr(ctx.rule.attr, "srcs_dir", None) else getattr(ctx.rule.files, "srcs", [])
    return (
        dart_info,
        dart_info.package_name,
        dart_info.lib_root,
        own_records,
        own_srcs,
        rule_deps,
    )

def _opaque_reason(ctx, dart_info, package_name, lib_root, own_records, own_srcs, rule_deps):
    """Why the target compiles no module because its sources cannot be named, or None."""
    srcs_dir = getattr(ctx.rule.attr, "srcs_dir", None)
    if srcs_dir:
        if not (len(own_srcs) == 1 and own_srcs[0].is_directory):
            return "its `srcs_dir` is not one directory (a `dart_source_set`)"
        if not package_name or not own_records:
            return "it names no Dart package (`package_name`), so its sources have no `package:` URI"
        return None
    if getattr(ctx.rule.attr, "members", None):
        # A merged library names each source by the member package whose `lib/` holds it.
        for f in own_srcs:
            if package_of_source(f.short_path, own_records) == None:
                return "its source %s is in none of its members' `lib/`" % f.short_path
        return None

    # A depset is true when it is not empty; asking does not flatten it.
    if not hasattr(ctx.rule.attr, "srcs") and dart_info.transitive_srcs and len(rule_deps) == 0:
        return "its rule has no `srcs`, so its files are not known at analysis"
    if not own_srcs:
        return None
    if not package_name or not own_records:
        return "it names no Dart package (`package_name`), so its sources have no `package:` URI"
    prefix = package_lib_prefix(lib_root)
    for f in own_srcs:
        if not f.short_path.startswith(prefix):
            return "its source %s is outside its package's `lib/`; move it there, or into the executable's own `srcs`" % f.short_path
    return None

def _collect_dep_mod_infos(rule_deps):
    """The dep `FlutterKernelModuleInfo` values, or the labels of the deps that carry none."""
    dep_mod_infos = [
        dep[FlutterKernelModuleInfo]
        for dep in rule_deps
        if type(dep) == "Target" and FlutterKernelModuleInfo in dep
    ]
    if len(dep_mod_infos) != len(rule_deps):
        return [str(dep.label) for dep in rule_deps if type(dep) != "Target" or FlutterKernelModuleInfo not in dep]
    return dep_mod_infos

def _direct_package_records(rule_deps):
    """The package records a target may import through its direct dependencies.

    Reads each direct dependency's `owned_packages` when it owns sources,
    falling back to its `transitive_packages` depset for a source-less
    facade or a target without `owned_packages`, without flattening any
    depset at analysis.
    """
    direct = []
    transitive = []
    for dep in rule_deps:
        if type(dep) != "Target" or DartInfo not in dep:
            continue
        owned = owned_package_records(dep[DartInfo])
        has_sources = bool(dep[DefaultInfo].files)
        if owned and has_sources:
            direct.extend(owned)
        else:
            transitive.append(dep[DartInfo].transitive_packages)
    return depset(direct = direct, transitive = transitive)

def _shared_package_records(own_records, rule_deps):
    """The records of the target's own packages that its direct dependencies own too.

    A compile does not take a source of its own that a dependency defines, and
    an input a compile named unused does not run it again: with these records
    among its arguments (a config keeps the first of a name), it runs again
    when a dependency it uses nothing of gets sources of one of its packages.
    """
    own = {record.package_name: True for record in own_records}
    return [
        record
        for dep in rule_deps
        if type(dep) == "Target" and DartInfo in dep and dep[DefaultInfo].files
        for record in owned_package_records(dep[DartInfo])
        if record.package_name in own
    ]

def _modular_consistency(label, own_records, rule_deps):
    """The package records, and why the direct edge cannot share one package config (None when it can).

    Returns `(records, reason)`: `records` is the
    `(own_records, transitive)` pair the module's package config is written
    from when the compile runs, with this target's record first (the config
    keeps the first record of a name, as `first_per_package` did over the
    flattened closure).
    """
    transitive = depset(
        transitive = [
            dep[DartInfo].transitive_packages
            for dep in rule_deps
            if type(dep) == "Target" and DartInfo in dep
        ],
    )
    records = (own_records, transitive)
    return records, _direct_records_reason(label, own_records, rule_deps)

def _modular_dep_closures(target, dep_kernels, rule_deps, own_srcs):
    """The postorder dep closures and ownership graphs propagated by the aspect."""
    dep_closure = depset(order = "postorder", transitive = [k.transitive_kmods for k in dep_kernels])
    dep_outline_closure = depset(order = "postorder", transitive = [k.transitive_koutlines for k in dep_kernels])
    upstream_excluded = depset(transitive = [k.closure_excluded for k in dep_kernels])
    cross_pkg_srcs = depset(transitive = [k.cross_pkg_srcs for k in dep_kernels])
    owned = depset(
        [(str(target.label), f.short_path) for f in own_srcs],
        transitive = [k.owned for k in dep_kernels],
    )
    edges = depset(
        [(str(target.label), str(dep.label)) for dep in rule_deps],
        transitive = [k.edges for k in dep_kernels],
    )
    return dep_closure, dep_outline_closure, upstream_excluded, cross_pkg_srcs, owned, edges

def _find_dep_base_dill(dep_kernels):
    """The first dep-seeded base dill triple, or empty defaults when no dep seeds one."""
    base_dill = None
    base_keys = None
    base_kmods = depset()
    for k in dep_kernels:
        kd = getattr(k, "base_dill", None)
        kk = getattr(k, "base_keys", None)
        if kd != None and kk != None:
            base_dill = kd
            base_keys = kk
            base_kmods = getattr(k, "base_kmods", depset())
            break
    return base_dill, base_keys, base_kmods

def _without_base_kmods(dep_closure, base_dill, base_keys, base_kmods):
    """`dep_closure` minus the modules a seeded base dill already holds (unchanged without one).

    A set difference, which a depset cannot express: the test (a terminal
    rule) expands both once. The difference is a `set`'s, which keeps the
    closure's order and runs no Starlark loop over it.
    """
    if base_dill == None or base_keys == None:
        return dep_closure

    # lint-allow: depset-flatten terminal: the base dill's modules, subtracted once per test
    base = base_kmods.to_list()
    if not base:
        return dep_closure

    # lint-allow: depset-flatten terminal: the test links its closure minus the base, once
    return depset(list(set(dep_closure.to_list()).difference(base)), order = "postorder")

def _recipe_id(ctx, compiled):
    """The key of a target's recipe in an application's closure: its label.

    A target with no sources of its own has the output folder of its build with it. Such a target compiles nothing,
    so two builds of it, each over its own `deps`, are no conflict and one program holds both. Two builds that
    compile have one key, by which `flavour_module_kernels` refuses them.

    Args:
        ctx: The aspect context.
        compiled: Whether the target has a module of its own.

    Returns:
        A string.
    """
    return str(ctx.label) if compiled else "%s in %s" % (ctx.label, ctx.bin_dir.path)

def is_whole_flutter(ctx):
    """Whether a target is the SDK's `package:flutter` with the libraries that read an app's flavor or version in it.

    Args:
        ctx: The aspect context.

    Returns:
        A bool.
    """
    if not ctx.label.repo_name or ctx.label.name != "flutter" or getattr(ctx.rule.attr, "package_name", "") != "flutter":
        return False
    if getattr(ctx.rule.attr, "package_part", None) != None:
        return False
    return any([key in ["*"] + APP_ENV_KEYS for key in getattr(ctx.rule.attr, "env_keys", [])])

def _recipes(ctx, dep_recipes, compiled):
    """The closure's recipes with this target's (`flavour_module_kernels`), or None outside an application's modules.

    Args:
        ctx: The aspect context.
        dep_recipes: `struct(ids, closure)` of the direct dependencies (`_modular_dep_state`), or None.
        compiled: `struct(tools, part)` of the target's module, or None for a target with no
            sources of its own.
    """
    if dep_recipes == None:
        return None
    node = struct(
        id = _recipe_id(ctx, compiled != None),
        label = ctx.label,
        dep_ids = tuple(dep_recipes.ids),
        tools = compiled.tools if compiled else None,
        part = compiled.part if compiled else None,
        whole_flutter = is_whole_flutter(ctx),
    )
    return depset(order = "postorder", direct = [node], transitive = dep_recipes.closure)

def _header_only_module_info(closures, base):
    """The provider list for a target with no own sources: dep closures only.

    Args:
        closures: struct with the dep closures: `dep_closure`,
            `dep_outline_closure`, `upstream_excluded`, `cross_pkg_srcs`,
            `owned`, `edges` and `flutter_tracked`.
        base: struct with the base dill triple seeded by deps: `base_dill`,
            `base_keys` and `base_kmods`.
    """
    extra_fields = _closed_outline_fields(closures.dep_outline_inputs, closures.dep_static_outlines)
    return [
        FlutterKernelModuleInfo(
            kernel_info = DartKernelInfo(
                kmod = None,
                koutline = None,
                transitive_kmods = closures.dep_closure,
                transitive_koutlines = closures.dep_outline_closure,
                modular = True,
                closure_excluded = closures.upstream_excluded,
                cross_pkg_srcs = closures.cross_pkg_srcs,
                owned = closures.owned,
                edges = closures.edges,
                base_dill = base.base_dill,
                base_keys = base.base_keys,
                base_kmods = base.base_kmods,
                unseeded_base_kmods = depset(),
                **extra_fields
            ),
            flutter_tracked = closures.flutter_tracked,
            test_snapshot = base.test_snapshot,
            registrant_twins = None,
            recipes = _recipes(closures.ctx, closures.recipes, None),
            recipe_id = _recipe_id(closures.ctx, False) if closures.recipes != None else None,
            root_anchors = getattr(closures, "root_anchors", []),
            dep_part = getattr(closures, "dep_part", None),
            transitive_source_texts = closures.texts,
        ),
    ]

_FLUTTER_TOOLCHAIN_TYPE = "@rules_flutter//flutter:toolchain_type"

def _toolchain_sdk_defines(ctx):
    """The SDK's version defines (`sdk_dart_defines`) of the Flutter toolchain `ctx` resolved, if any."""
    toolchain = ctx.toolchains[_FLUTTER_TOOLCHAIN_TYPE] if _FLUTTER_TOOLCHAIN_TYPE in ctx.toolchains else None
    return sdk_dart_defines(toolchain.flutter_sdk_info if toolchain else None)

def _define_files(options):
    """The defines Files of a module compile's `options`, in the order the compile reads them."""
    first = getattr(options, "define_file", None)
    return ([first] if first != None else []) + list(getattr(options, "define_files", []))

def _with_version_defines(env, version_defines):
    """`env` (`entry_dart_env`) with the app's version defines File (`app_version_outputs`) after its own.

    Args:
        env: struct(defines, flagfile).
        version_defines: The File, or None.

    Returns:
        struct(defines, flagfile, more_flagfiles).
    """
    return struct(defines = env.defines, flagfile = env.flagfile, more_flagfiles = [version_defines] if version_defines != None else [])

def _flutter_module_options(env, platform_dill, droppable, frontend_flags, extra_defines = [], native_assets = None, sdk_defines = [], unused_inputs = True, embed_sources = False, env_keys = None, target_label = "", target = "flutter"):
    """The `flutter_kernel_module_action` options of a Flutter-target module compile.

    Args:
        env: struct(defines, flagfile): the environment of the compile (`module_dart_env` or `entry_dart_env`).
        platform_dill: The platform `.dill` the module compiles against.
        droppable: Whether the module is a dependency module the link may drop.
        frontend_flags: Extra frontend flags (`--track-widget-creation` for a tracking application).
        extra_defines: Defines after the environment's (the SDK `flutter` module's registrant URI).
        native_assets: The native-assets mapping an entry embeds, or None.
        sdk_defines: The SDK's version defines (`sdk_dart_defines`), last: the same for every module of a
            toolchain, so they split no sharing.
        unused_inputs: Whether the compile writes an `.unused_inputs` list.
        embed_sources: Whether the module compile embeds source text (`--embed-sources`).
        env_keys: Checked environment keys (`--env-key`), or None to skip checking.
        target_label: Label string reported on `--check-env-keys` errors.
        target: The front end's target: `flutter`, or `dartdevc` for a web module.

    Returns:
        The `options` struct for `flutter_kernel_module_action`.
    """
    return struct(
        defines = env.defines + extra_defines + sdk_defines,
        define_file = env.flagfile,
        define_files = getattr(env, "more_flagfiles", []),
        exclude_non_sources = True,
        droppable = droppable,
        target = target,
        platform_dill = platform_dill,
        libraries_json = None,
        libraries_platform = None,
        extra_libraries = ["ui", "nativewrappers"],
        scheme = APP_SCHEME,
        extra_frontend_flags = frontend_flags,
        native_assets = native_assets,
        embed_sources = embed_sources,
        unused_inputs = unused_inputs,
        env_keys = env_keys,
        target_label = target_label,
    )

def module_pack_use(target_name, package_name, workspace_name, tracked, record_env, worker, tools, pack, pack_output, pack_tracks):
    """Whether a module compile takes a pack of prebuilt modules, or writes one.

    A pack holds the target `flutter` of `package:flutter`, as a lock of an external repository gives it: as tests and
    debug applications share it, with widget creation tracking and the record of its environment, or, with
    `//flutter:test_track_widget_creation` off, as tests without tracking compile it. The web's pack holds it as debug web
    applications share it, with both. Only a compile of the pack's kind asks. A pack does not hold `flutter_app_env`, the few libraries that read an app's flavor or version, so that one
    does not ask. The module compiler finds no match without a worker.

    Args:
        target_name: The name of the module's target.
        package_name: The module's `package:` name.
        workspace_name: The repository of the module's target, empty for the main one.
        tracked: Whether the module tracks widget creation.
        record_env: Whether the compile records its environment.
        worker: Whether the compile may run in a persistent worker.
        tools: The kernel tools struct.
        pack: The pack File, or None.
        pack_output: Whether `//flutter/private:module_pack_output` is set.
        pack_tracks: Whether the pack is the one with widget creation tracking.

    Returns:
        struct(pack, write): the pack to name (File or None), and whether to write one.
    """
    eligible = (target_name == "flutter" and package_name == "flutter" and bool(workspace_name) and
                tracked == pack_tracks and record_env == pack_tracks and worker and getattr(tools, "prebuilt_module", False))
    write = eligible and pack_output
    return struct(pack = pack if eligible and not write else None, write = write)

def module_text_use(embed_sources, tools):
    """Where the source text of an application's module goes.

    The text stays out of the kernels, so only a program that asks for it at its link loads it. A module compiler
    that cannot write it to a file of its own embeds it.

    Args:
        embed_sources: Whether the program carries the text (`//flutter:embed_sources`).
        tools: The kernel tools struct.

    Returns:
        struct(embed, apart): whether the compile embeds the text, and whether it writes it to its own file.
    """
    apart = getattr(tools, "texts", False)
    return struct(embed = embed_sources and not apart, apart = embed_sources and apart)

def _compile_main_kmod(ctx, tools, flutter_sdk_info, spec):
    """Compile the target's own sources into the debug `.flutter.kmod` directory.

    Args:
        ctx: The aspect context.
        tools: The kernel tools struct matching `flutter_sdk_info`.
        flutter_sdk_info: `FlutterSdkInfo` from the active Flutter toolchain.
        spec: struct with the target's module inputs: `target_name`,
            `package_name`, `sources` (the target's own `struct(uri, file)`
            sources), `records` (the package records), `dep_outline_closure`,
            `upstream_excluded`, `frontend_flags`, `dep_library_digests` and `world` (`_module_world`).

    Returns:
        `(kmod, koutline, excluded, library_digests, part, texts)`. `part` is
        the compile's recipe for the application's per-flavour fix-up when
        `spec.record_env`, else None. `texts` is the File with the module's
        source text when its kernels hold none and `spec.embed_sources`, else
        None.
    """
    world = spec.world
    stem = spec.target_name + world.stem
    kmod = ctx.actions.declare_directory(stem + world.extension)
    koutline, koutline_raw = _declare_outline(ctx, stem, ctx.label)
    digest_srcs = [s.file for s in spec.sources]

    # Locked pub and SDK packages disable LIBRARY_DIGESTS_FEATURE so they skip them.
    library_digests = declare_library_digests(ctx, stem, koutline, digest_srcs) if LIBRARY_DIGESTS_FEATURE not in ctx.disabled_features else None
    env = module_dart_env(ctx)
    extra_defines = [_REGISTRANT_DEFINE] if spec.package_name == "flutter" and not world.web else []
    sdk_defines = sdk_dart_defines(flutter_sdk_info)

    # An application's module records what it reads of the environment: each flavour copies it, or compiles it again.
    env_record = ctx.actions.declare_file(stem + ".env", sibling = kmod) if spec.record_env else None
    unused = ctx.actions.declare_file(kmod.basename + ".unused_inputs", sibling = kmod) if spec.record_env else None
    toolchain = ctx.toolchains["@rules_flutter//flutter:toolchain_type"]
    web_pack = (ctx.files._web_module_pack or [None])[0] if world.web else None
    pack_use = module_pack_use(
        ctx.label.name,
        spec.package_name,
        ctx.label.workspace_name,
        bool(spec.frontend_flags),
        spec.record_env,
        not _is_manual(ctx),
        tools,
        web_pack if world.web else getattr(toolchain, "module_pack", None),
        getattr(toolchain, "module_pack_output", False),
        # A web application tracks widget creation, unless it says otherwise itself.
        world.web or getattr(toolchain, "module_pack_tracks", False),
    )
    text_use = module_text_use(spec.embed_sources, tools)

    # The pack of an application's module holds the text file too, and only a compile with the same outputs takes it:
    # with `embed_sources` off the file is written, and no program links it. A web module has no such file: its maps
    # hold the text, and a pack that is asked with one more output has no module for it.
    apart = text_use.apart or (pack_use.pack != None and not world.web and spec.record_env and getattr(tools, "texts", False))
    texts = ctx.actions.declare_file(stem + ".texts", sibling = kmod) if apart else None
    excluded = flutter_kernel_module_action(
        ctx = ctx,
        tools = tools,
        module = struct(
            texts = texts,
            prebuilt_pack = pack_use.pack,
            pack_output = ctx.actions.declare_file(stem + ".module_pack", sibling = kmod) if pack_use.write else None,
            sources = spec.sources,
            packages = spec.records,
            dep_kmods = spec.dep_outline_closure,
            output = kmod,
            koutline = koutline_raw or koutline,
            closed_outline = spec.closed_outline,
            extra_inputs = None,
            closure_excluded = spec.upstream_excluded,
            library_digests = library_digests,
            dep_library_digests = spec.dep_library_digests,
            closure_root_files = getattr(spec, "closure_root_files", ()),
            env_record = env_record,
            unused_inputs_list = unused,
        ),
        options = _flutter_module_options(
            env,
            world.platform_dill,
            True,
            spec.frontend_flags,
            extra_defines,
            sdk_defines = sdk_defines,
            embed_sources = text_use.embed,
            env_keys = getattr(spec, "env_keys", None),
            target_label = getattr(spec, "target_label", ""),
            target = world.target,
        ),
    )
    if koutline_raw != None:
        _publish_outline(ctx, koutline_raw, koutline)
    part = None
    if spec.record_env:
        part = struct(
            stem = stem,
            # A depset holds the recipe: its values are immutable.
            sources = tuple(spec.sources),
            records = (tuple(spec.records[0]), spec.records[1]),
            world = world,
            frontend_flags = tuple(spec.frontend_flags),
            extra_defines = tuple(extra_defines),
            sdk_defines = tuple(sdk_defines),
            embed_sources = text_use.embed,
            env_keys = getattr(spec, "env_keys", None),
            target_label = getattr(spec, "target_label", ""),
            shared = struct(
                kmod = kmod,
                koutline = koutline,
                excluded = excluded,
                unused = unused,
                env_record = env_record,
                library_digests = None if library_digests == None else struct(
                    koutline = library_digests.koutline,
                    root = library_digests.root,
                    keys = tuple(library_digests.keys),
                    shards = library_digests.shards,
                    files = tuple(library_digests.files),
                    inputs = library_digests.inputs,
                ),
            ),
        )
    return kmod, koutline, excluded, library_digests, part, (texts if text_use.apart else None)

TEST_SNAPSHOT_FILES = {
    "four_files": (
        "vm_snapshot_data.bin",
        "vm_snapshot_instructions.bin",
        "isolate_snapshot_data.bin",
        "isolate_snapshot_instructions.bin",
    ),
    "two_files": (
        "vm_snapshot_data.bin",
        "vm_snapshot_instructions.bin",
    ),
}

def flutter_test_snapshot_command(flag_form, kind = "core"):
    """POSIX shell script for `FlutterTestSnapshot`, parametrized by SDK line `test_snapshot_flag_form`.

    Arguments passed to the shell (`$1..$4`): `gen_snapshot`, `platform_dill`,
    `base_dill`, and the output `snapshot_dir`.

    `kind = "core"`: one `gen_snapshot --snapshot_kind=core` run writes the framework's core
    snapshot, which `flutter_tester` starts from (#1358). With the
    `two_files` form (Flutter 3.47 and later) its two files hold the VM and
    the isolate snapshot together, and the runner passes them for the
    isolate flags too; with `four_files` (Flutter 3.44) the isolate snapshot
    gets two files of its own (`TEST_SNAPSHOT_FILES`).

    The snapshot holds the framework loaded, not compiled, so a test
    JIT-compiles every function on its first call, as from the base `.dill`.
    Compiling it ahead (an app-jit snapshot with `--compile_all`) made widget
    tests start faster (0.80 s against 1.06 s for a small `testWidgets`
    file), but its action peaks at about 900 MB and each running widget
    test's `flutter_tester` at about 290 MB instead of about 140 MB (#1356).
    No tool Flutter ships can compile only the code tests use: an app-jit
    snapshot without `--compile_all` held the core snapshot again plus 40 KB
    of code. `core` writes the core snapshot alone, at about 190 MB
    peak in 0.3 s and 72 MB on disk (#1358).

    `kind = "compiled"`, which the default of `//flutter:test_snapshot_kind`
    takes on Linux outside `bazel coverage`, pays that cost: after the core run, a second `gen_snapshot` run loads the
    core snapshot and writes an app-jit snapshot with `--compile_all` into the
    two isolate files, for both flag forms. About 950 MB peak and 9 s.

    Args:
      flag_form: Snapshot CLI flag style (`"two_files"` or `"four_files"`).
      kind: `"core"` or `"compiled"`.

    Returns:
      The POSIX shell command string for `ctx.actions.run_shell`.
    """
    if flag_form not in TEST_SNAPSHOT_FILES:
        fail("flutter_test_snapshot_command: unknown test_snapshot_flag_form %r" % flag_form)
    if kind == "compiled":
        return _compiled_test_snapshot_command(flag_form)
    if kind != "core":
        fail("flutter_test_snapshot_command: unknown kind %r" % kind)
    if flag_form == "four_files":
        outputs = (
            '--vm_snapshot_data="$out/vm_snapshot_data.bin" ' +
            '--vm_snapshot_instructions="$out/vm_snapshot_instructions.bin" ' +
            '--isolate_snapshot_data="$out/isolate_snapshot_data.bin" ' +
            '--isolate_snapshot_instructions="$out/isolate_snapshot_instructions.bin"'
        )
    else:
        outputs = (
            '--snapshot_data="$out/vm_snapshot_data.bin" ' +
            '--snapshot_text="$out/vm_snapshot_instructions.bin"'
        )
    return "\n".join([
        "set -eu",
        'out="$4"',
        'work="$out/_work"',
        'mkdir -p "$work"',
        'cat "$2" "$3" > "$work/all.dill"',
        '"$1" --deterministic --snapshot_kind=core --enable_mirrors=false --enable_asserts ' + outputs + ' "$work/all.dill"',
        'rm -rf "$work"',
    ])

def _compiled_test_snapshot_command(flag_form):
    """The `compiled` script of `flutter_test_snapshot_command`: a core run, then an app-jit run on top of it."""
    if flag_form == "four_files":
        # 3.44: the core run's isolate snapshot only feeds the second run, which writes the runner's isolate files.
        core_data = '"$work/core_isolate_data.bin"'
        core_instructions = '"$work/core_isolate_instructions.bin"'
        core_outputs = (
            '--vm_snapshot_data="$out/vm_snapshot_data.bin" ' +
            '--vm_snapshot_instructions="$out/vm_snapshot_instructions.bin" ' +
            "--isolate_snapshot_data=" + core_data + " " +
            "--isolate_snapshot_instructions=" + core_instructions
        )
        jit_outputs = (
            '--isolate_snapshot_data="$out/isolate_snapshot_data.bin" ' +
            '--isolate_snapshot_instructions="$out/isolate_snapshot_instructions.bin"'
        )
    else:
        core_data = '"$out/vm_snapshot_data.bin"'
        core_instructions = '"$out/vm_snapshot_instructions.bin"'
        core_outputs = "--snapshot_data=" + core_data + " --snapshot_text=" + core_instructions
        jit_outputs = (
            '--snapshot_data="$out/isolate_snapshot_data.bin" ' +
            '--snapshot_text="$out/isolate_snapshot_instructions.bin"'
        )
    return "\n".join([
        "set -eu",
        'out="$4"',
        'work="$out/_work"',
        'mkdir -p "$work"',
        'cat "$2" "$3" > "$work/all.dill"',
        '"$1" --deterministic --snapshot_kind=core --enable_mirrors=false --enable_asserts ' + core_outputs + ' "$work/all.dill"',
        '"$1" --deterministic --snapshot_kind=app-jit --enable_mirrors=false --enable_asserts --compile_all ' +
        '--load_vm_snapshot_data="$out/vm_snapshot_data.bin" ' +
        '--load_vm_snapshot_instructions="$out/vm_snapshot_instructions.bin" ' +
        "--load_isolate_snapshot_data=" + core_data + " " +
        "--load_isolate_snapshot_instructions=" + core_instructions + " " +
        jit_outputs + ' "$work/all.dill"',
        'rm -rf "$work"',
    ])

def _compiled_snapshot_resources(_os, _inputs_size):
    """What the `--compile_all` run takes: one CPU, and its measured peak of 909 MB rounded up."""
    return {"cpu": 1, "memory": 950}

def _snapshot_kind(ctx):
    # `flutter_tester` maps the code of `compiled` from a file and runs it. GitHub's hosted Macs allow that; on a Mac
    # mini of ours it ends with SIGBUS or "Snapshot is misaligned", on every SDK line, whoever asked for `compiled`.
    macos = getattr(ctx.attr, "_macos_constraint", None)
    if macos != None and ctx.target_platform_has_constraint(macos[platform_common.ConstraintValueInfo]):
        return "core"
    flag = getattr(ctx.attr, "_test_snapshot_kind", None)
    kind = flag[BuildSettingInfo].value if flag != None else "core"
    if kind != "auto":
        return kind

    # The VM reports more of the framework's own functions from `compiled`, so coverage that counts them would differ.
    # `low_memory_tests` is a feature, not a flag, so that rules_dart's `consumer_low_ram.bazelrc`, which pure Dart
    # projects import too, can turn it on.
    return "core" if ctx.configuration.coverage_enabled or "low_memory_tests" in ctx.features else "compiled"

def _snapshot_enabled(ctx):
    flag = getattr(ctx.attr, "_test_snapshot", None)
    if flag == None or not flag[BuildSettingInfo].value:
        return False
    windows = getattr(ctx.attr, "_windows_constraint", None)
    if windows != None and ctx.target_platform_has_constraint(windows[platform_common.ConstraintValueInfo]):
        return False
    return True

def _build_flutter_test_snapshot(ctx, flutter_sdk_info, target_name, base_dill):
    """Compile the snapshot directory of `platform_strong.dill` + `base_dill` for `flutter_test`."""
    host_gen_snapshot = getattr(flutter_sdk_info, "host_gen_snapshot", None)
    if base_dill == None or host_gen_snapshot == None or flutter_sdk_info.platform_kernel_dill == None:
        return None
    if not _snapshot_enabled(ctx):
        return None
    flag_form = getattr(getattr(flutter_sdk_info, "line", None), "test_snapshot_flag_form", "two_files")
    kind = _snapshot_kind(ctx)

    # A name for each kind, so `bazel test` after `bazel coverage` finds its own snapshot again.
    snapshot_dir = ctx.actions.declare_directory(target_name + (".compiled" if kind == "compiled" else "") + ".flutter_base_snapshot")
    ctx.actions.run_shell(
        inputs = [flutter_sdk_info.platform_kernel_dill, base_dill],
        tools = [host_gen_snapshot],
        outputs = [snapshot_dir],
        command = flutter_test_snapshot_command(flag_form, kind),
        arguments = [
            host_gen_snapshot.path,
            flutter_sdk_info.platform_kernel_dill.path,
            base_dill.path,
            snapshot_dir.path,
        ],
        mnemonic = "FlutterTestSnapshot",
        progress_message = "Snapshotting Flutter test base %s" % snapshot_dir.short_path,
        resource_set = _compiled_snapshot_resources if kind == "compiled" else None,
        toolchain = "@rules_flutter//flutter:toolchain_type",
    )
    return snapshot_dir

def _text_kwargs(texts):
    """The `texts` of a `kernel_link_action`: none for modules that have none, as a rules_dart without the argument compiles them."""
    return {"texts": texts} if texts else {}

def _closure_texts(infos):
    """The source texts of the closures of these `FlutterKernelModuleInfo`s."""
    return depset(transitive = [i.transitive_source_texts for i in infos if getattr(i, "transitive_source_texts", None)])

def _test_texts(ctx, texts):
    """The source texts a test's kernel and its framework base hold: none, unless `//flutter:embed_test_sources` asks for them.

    Every test process decodes the text of its whole program at its start.
    """
    flag = getattr(ctx.attr, "_embed_test_sources", None)
    return texts if flag != None and flag[BuildSettingInfo].value else None

def _link_flutter_test_base(ctx, target_name, package_name, kmod, dep_closure, base_dill, base_keys, base_kmods, texts):
    """Seed the `flutter_test` base dill from the debug modules; returns the base triple."""
    if package_name == "flutter_test" and hasattr(ctx.executable, "_kernel_link"):
        base_dill = ctx.actions.declare_file(target_name + ".flutter_base.dill")
        base_keys = ctx.actions.declare_file(target_name + ".flutter_base.keys")

        # lint-allow: depset-flatten only the `flutter_test` package's own library seeds the base dill, once per configuration
        seed_modules = [kmod] + dep_closure.to_list()
        kernel_link_action(
            ctx,
            dep_closure,
            entry = None,
            output = base_dill,
            seed_modules = seed_modules,
            write_keys = base_keys,
            **_text_kwargs(_test_texts(ctx, texts))
        )
        base_kmods = depset(direct = [kmod], transitive = [dep_closure])
    return base_dill, base_keys, base_kmods

def _modular_dep_state(label, rule_deps, own_records, record_env = False):
    """The validated dependency kernel state, or why the target compiles no module.

    Collects the deps' `FlutterKernelModuleInfo` values and checks the closure
    agrees on one modular world. A debug program that reaches a target that
    fails them fails, with the reason this returns.

    Args:
        label: The target's label, for the reason.
        rule_deps: The target's dependency Targets.
        own_records: The `DartPackageInfo` records of the target's own packages: one, or one per member of a merged cycle.
        record_env: Whether the module is an application's, which collects its closure's recipes.

    Returns:
        struct(dep_kernels, records, flutter_tracked, test_snapshot, recipes), or
        a reason string when a dep compiles no module or the closure disagrees.
    """
    dep_mod_infos = _collect_dep_mod_infos(rule_deps)
    if dep_mod_infos and type(dep_mod_infos[0]) == "string":
        return "%s compiles no module: its dependencies %s carry no Flutter kernel module" % (label, ", ".join(dep_mod_infos))
    dep_kernels = [m.kernel_info for m in dep_mod_infos]

    for k in dep_kernels:
        if not k.modular:
            return getattr(k, "not_modular", None) or "%s compiles no module: a dependency compiles none" % label
    records, reason = _modular_consistency(label, own_records, rule_deps)
    if reason != None:
        return "%s compiles no module: %s" % (label, reason)
    dep_tracked = [getattr(m, "flutter_tracked", None) for m in dep_mod_infos if getattr(m, "flutter_tracked", None) != None]
    dep_snapshots = [getattr(m, "test_snapshot", None) for m in dep_mod_infos if getattr(m, "test_snapshot", None) != None]
    return struct(
        dep_mod_infos = dep_mod_infos,
        dep_kernels = dep_kernels,
        records = records,
        flutter_tracked = dep_tracked[0] if dep_tracked else None,
        test_snapshot = dep_snapshots[0] if dep_snapshots else None,
        recipes = _dep_recipes(dep_mod_infos) if record_env else None,
        root_anchors = direct_dep_root_files(dep_mod_infos),
    )

def _dep_recipes(dep_mod_infos):
    """The direct dependencies' recipe ids and closures, for `_recipes`."""
    for m in dep_mod_infos:
        if getattr(m, "recipe_id", None) == None:
            fail("an application's debug module depends on a module with no recipe: %s" % m.kernel_info.kmod)
    return struct(
        ids = [m.recipe_id for m in dep_mod_infos],
        closure = [m.recipes for m in dep_mod_infos],
    )

def _compile_target_kernels(ctx, tools, flutter_sdk_info, target_name, package_name, job):
    """Compiles a target's own module and returns the provider list.

    Args:
        ctx: The aspect context.
        tools: The kernel tools struct matching `flutter_sdk_info`.
        flutter_sdk_info: `FlutterSdkInfo` from the active Flutter toolchain.
        target_name: The target's short name, for output paths.
        package_name: The target's `package:` name.
        job: struct with the target's module inputs: `lib_root`, `own_srcs`, `own_records`, `records`,
            `dep_closure`, `dep_outline_closure`, `upstream_excluded`,
            `cross_pkg_srcs`, `owned`, `edges`, `base_dill`, `base_keys`,
            `base_kmods`, `flutter_tracked`, `frontend_flags`,
            `dep_library_digests`, `world` (`_module_world`) and `recipes` (the
            dependencies' recipes of an application's module, else None).
    """
    if not package_name:
        # A merged cycle names no one package: each source is named by the member package whose `lib/` holds it.
        root_of = {pkg.package_name: pkg.lib_root for pkg in job.own_records}
        sources = []
        for f in job.own_srcs:
            name = package_of_source(f.short_path, job.own_records)
            sources.append(library_module_source(name, root_of[name], f))
    else:
        sources = [library_module_source(package_name, job.lib_root, f) for f in job.own_srcs]
    spec = struct(
        target_name = target_name,
        package_name = package_name,
        sources = sources,
        records = job.records,
        dep_outline_closure = job.dep_outline_inputs if job.dep_outline_inputs != None else job.dep_outline_closure,
        closed_outline = ("static" if job.static_outline else True) if job.dep_outline_inputs != None else False,
        upstream_excluded = job.upstream_excluded,
        frontend_flags = job.frontend_flags,
        embed_sources = job.embed_sources,
        dep_library_digests = job.dep_library_digests,
        closure_root_files = getattr(job, "closure_root_files", ()),
        record_env = job.recipes != None,
        env_keys = getattr(job, "env_keys", None),
        target_label = getattr(job, "target_label", ""),
        world = job.world,
    )
    kmod, koutline, excluded, library_digests, part, own_texts = _compile_main_kmod(
        ctx = ctx,
        tools = tools,
        flutter_sdk_info = flutter_sdk_info,
        spec = spec,
    )
    texts = depset(direct = [own_texts] if own_texts != None else [], transitive = [job.texts])
    base_dill, base_keys, base_kmods = job.base_dill, job.base_keys, job.base_kmods
    if not job.world.web:
        base_dill, base_keys, base_kmods = _link_flutter_test_base(
            ctx,
            target_name,
            package_name,
            kmod,
            job.dep_closure,
            base_dill,
            base_keys,
            base_kmods,
            texts,
        )
    test_snapshot = job.test_snapshot
    if package_name == "flutter_test" and base_dill != None:
        test_snapshot = _build_flutter_test_snapshot(ctx, flutter_sdk_info, target_name, base_dill)

    test_part = None
    if (
        _shared_test_part_enabled(ctx) and
        not getattr(job, "skip_shared_part", False) and
        not _is_windows_target(ctx) and
        not _no_shared_part_package(package_name) and
        len(job.own_srcs) >= _SHARED_TEST_PART_MIN and
        hasattr(ctx.executable, "_kernel_link")
    ):
        test_part = struct(
            dill = ctx.actions.declare_file(target_name + ".flutter.part.dill"),
            keys = ctx.actions.declare_file(target_name + ".flutter.part.keys"),
            src_count = len(job.own_srcs),
        )
        kernel_link_action(
            ctx,
            depset(order = "postorder", direct = [kmod], transitive = [job.dep_closure]),
            output = test_part.dill,
            part_of = kmod,
            part_keys_out = test_part.keys,
            part_skip_packages = _FLUTTER_TEST_BASE_PACKAGES,
        )

    extra_kernel_fields = _closed_outline_fields(
        depset([koutline]) if job.dep_outline_inputs != None and not job.static_outline else None,
        depset(order = "postorder", direct = [koutline], transitive = [job.dep_outline_closure]) if job.static_outline else job.dep_static_outlines,
    )
    if test_part != None:
        extra_kernel_fields["part"] = test_part

    return [
        FlutterKernelModuleInfo(
            kernel_info = DartKernelInfo(
                kmod = kmod,
                koutline = koutline,
                library_digests = library_digests,
                transitive_kmods = depset(order = "postorder", direct = [kmod], transitive = [job.dep_closure]),
                transitive_koutlines = depset(order = "postorder", direct = [koutline], transitive = [job.dep_outline_closure]),
                modular = True,
                closure_excluded = depset(direct = [excluded], transitive = [job.upstream_excluded]),
                cross_pkg_srcs = job.cross_pkg_srcs,
                owned = job.owned,
                edges = job.edges,
                base_dill = base_dill,
                base_keys = base_keys,
                base_kmods = base_kmods,
                unseeded_base_kmods = depset(),
                **extra_kernel_fields
            ),
            flutter_tracked = bool(job.frontend_flags) if package_name == "flutter" else job.flutter_tracked,
            test_snapshot = test_snapshot,
            registrant_twins = None,
            recipes = _recipes(ctx, job.recipes, struct(
                tools = tools,
                part = part,
            )),
            recipe_id = _recipe_id(ctx, True) if job.recipes != None else None,
            root_anchors = [f for f in getattr(job, "closure_root_files", ()) if _root_path(f) != _root_path(koutline)],
            dep_part = getattr(job, "dep_part", None),
            transitive_source_texts = texts,
        ),
    ]

def _module_world(platform_dill, web = False):
    """What tells a closure's web modules from its kernel modules.

    Args:
        platform_dill: The platform `.dill` the modules compile against.
        web: Whether they are a web application's.

    Returns:
        struct(web, target, platform_dill, stem, extension): `stem` and `extension` follow a target's name in the
        name of its module.
    """
    return struct(
        web = web,
        target = "dartdevc" if web else "flutter",
        platform_dill = platform_dill,
        stem = ".flutter.web" if web else ".flutter",
        extension = ".jsmod" if web else ".kmod",
    )

def _flutter_kernel_module_aspect_impl(target, ctx):
    # The aspect of an application, a tracked `flutter_test` and a Linux integration test (it takes
    # `tracks_modules`) compiles modules where `debug_modules` is on: a profile or release application and
    # integration test turn it off and compile whole-program AOT, a test compiles modules in every mode. Its outputs carry an `.app_debug` stem so they never collide with the
    # `flutter_kernel_module_aspect` outputs for a library both reach in one configuration.
    app = hasattr(ctx.attr, "tracks_modules")
    tracked = getattr(ctx.attr, "tracks_modules", False)
    if ctx.rule.kind == "flutter_test_deps":
        return [ModuleEdgeInfo(deps = ctx.rule.attr.deps)]
    web = hasattr(ctx.attr, "_web_platform_dill")
    embed_sources = app and not web and ctx.attr._embed_sources[BuildSettingInfo].value
    if DartInfo not in target or (app and not ctx.attr._debug_modules[BuildSettingInfo].value):
        return _no_flutter_kernel_module()
    if web and ctx.attr._web_debug_compiler[BuildSettingInfo].value != "dartdevc":
        return _no_flutter_kernel_module()

    # A target that stands for a library (a merged pub cycle's member, a pub `test` package) is that library's
    # module, as in rules_dart's aspect: the library compiles once and every target naming it links the same module.
    library = getattr(ctx.rule.attr, "library", None)
    if type(library) == "Target" and FlutterKernelModuleInfo in library:
        return [library[FlutterKernelModuleInfo]]

    flutter_toolchain = ctx.toolchains["@rules_flutter//flutter:toolchain_type"]
    flutter_sdk_info = flutter_toolchain.flutter_sdk_info if flutter_toolchain else None
    if flutter_sdk_info == None or flutter_sdk_info.platform_kernel_dill == None:
        return _no_flutter_kernel_module("%s compiles no module: the Flutter toolchain has no debug platform kernel" % ctx.label)
    tools = flutter_kernel_tools_for(ctx, flutter_sdk_info)
    if tools == None:
        return _no_flutter_kernel_module(no_flutter_module_compiler_error(ctx.label, flutter_sdk_info))
    if web and not getattr(flutter_toolchain, "dart_module_compiler_web", False):
        return _no_flutter_kernel_module("%s compiles no web module: the module compiler of the Flutter toolchain has no web target" % ctx.label)
    world = _module_world(ctx.file._web_platform_dill if web else flutter_sdk_info.platform_kernel_dill, web)

    dart_info, package_name, lib_root, own_records, own_srcs, rule_deps = _modular_gate_inputs(ctx, target)
    opaque = _opaque_reason(ctx, dart_info, package_name, lib_root, own_records, own_srcs, rule_deps)
    if opaque != None:
        return _no_flutter_kernel_module("%s compiles no module: %s" % (ctx.label, opaque))

    dep = _modular_dep_state(ctx.label, rule_deps = rule_deps, own_records = own_records, record_env = app)
    if type(dep) == "string":
        return _no_flutter_kernel_module(dep)

    dep_closure, dep_outline_closure, upstream_excluded, cross_pkg_srcs, owned, edges = _modular_dep_closures(
        target,
        dep.dep_kernels,
        rule_deps,
        own_srcs,
    )

    # With strict layering on, a main-repo module without dependency sources to
    # compile can import only its own and direct dependencies' packages, so its
    # package config needs only those records instead of the whole closure.
    check_imports = "dart_layering_check" not in ctx.disabled_features and not ctx.label.workspace_name
    records = (
        own_records + _shared_package_records(own_records, rule_deps),
        _direct_package_records(rule_deps) if check_imports and not cross_pkg_srcs else dep.records[1],
    )
    base_dill, base_keys, base_kmods = _find_dep_base_dill(dep.dep_kernels)
    closed = _closed_outlines(ctx)

    # An external module is declared in full by every dependant and carried by no outline.
    static = closed and bool(own_srcs) and bool(target.label.workspace_name)
    dep_outline_inputs = closed_dep_outline_inputs(dep.dep_kernels, static) if closed else None
    dep_static_outlines = closed_dep_static_outlines(dep.dep_kernels) if closed else None

    texts = _closure_texts(dep.dep_mod_infos)
    dep_part = None if _no_shared_part_package(package_name) else _best_dep_part(ctx, dep.dep_mod_infos)

    if not own_srcs:
        return _header_only_module_info(
            closures = struct(
                ctx = ctx,
                recipes = dep.recipes,
                flutter_tracked = dep.flutter_tracked,
                dep_closure = dep_closure,
                dep_outline_closure = dep_outline_closure,
                dep_outline_inputs = dep_outline_inputs,
                dep_static_outlines = dep_static_outlines,
                upstream_excluded = upstream_excluded,
                cross_pkg_srcs = cross_pkg_srcs,
                owned = owned,
                edges = edges,
                root_anchors = dep.root_anchors,
                dep_part = dep_part,
                texts = texts,
            ),
            base = struct(
                base_dill = base_dill,
                base_keys = base_keys,
                base_kmods = base_kmods,
                test_snapshot = dep.test_snapshot,
            ),
        )

    return _compile_target_kernels(
        ctx = ctx,
        tools = tools,
        flutter_sdk_info = flutter_sdk_info,
        target_name = target.label.name + (
            ("" if tracked else ".untracked") if web else (".app_debug" if app else "") + (".tracked" if tracked else "")
        ),
        package_name = package_name,
        job = struct(
            lib_root = lib_root,
            own_srcs = own_srcs,
            own_records = own_records,
            records = records,
            dep_closure = dep_closure,
            dep_outline_closure = dep_outline_closure,
            dep_outline_inputs = dep_outline_inputs,
            dep_static_outlines = dep_static_outlines,
            static_outline = static,
            upstream_excluded = upstream_excluded,
            cross_pkg_srcs = cross_pkg_srcs,
            owned = owned,
            edges = edges,
            base_dill = base_dill,
            base_keys = base_keys,
            base_kmods = base_kmods,
            test_snapshot = dep.test_snapshot,
            flutter_tracked = dep.flutter_tracked,
            frontend_flags = [TRACK_WIDGET_CREATION_FLAG] if tracked else [],
            embed_sources = embed_sources,
            dep_library_digests = dep_library_digests(dep.dep_kernels),
            closure_root_files = dep.root_anchors,
            recipes = dep.recipes,
            world = world,
            skip_shared_part = web or (app and not tracked),
            dep_part = dep_part,
            texts = texts,
            env_keys = None if "*" in getattr(ctx.rule.attr, "env_keys", ["*"]) else tuple(getattr(ctx.rule.attr, "env_keys", ["*"])),
            target_label = str(target.label),
        ),
    )

def _module_aspect(extra_attrs):
    """Builds a module aspect over `deps`.

    Args:
        extra_attrs: Attrs added to the aspect's own: the `tracks_modules` parameter makes it the
            `flutter_application` / `flutter_test` aspect, which registers modules where `debug_modules` is on.

    Returns:
        The aspect compiling each `DartInfo` library into a modular `.flutter.kmod` directory.
    """
    return aspect(
        implementation = _flutter_kernel_module_aspect_impl,
        attr_aspects = ["deps", "library"],
        attrs = KERNEL_MODULE_ATTRS | EXECUTABLE_DEFINES_ATTRS | extra_attrs | {
            "_extra_dart_defines": attr.label(
                doc = "The //flutter:extra_dart_defines build setting, read for the aspect's module compiles.",
                default = Label("//flutter:extra_dart_defines"),
                providers = [BuildSettingInfo],
            ),
            "_test_snapshot": attr.label(
                doc = "The //flutter:test_snapshot build setting, controlling flutter_test framework snapshot generation.",
                default = Label("//flutter:test_snapshot"),
                providers = [BuildSettingInfo],
            ),
            "_embed_test_sources": attr.label(
                doc = "The //flutter:embed_test_sources build setting: whether the flutter_test framework base holds source text.",
                default = Label("//flutter:embed_test_sources"),
                providers = [BuildSettingInfo],
            ),
            "_flutter_test_part": attr.label(
                doc = "The //flutter:flutter_test_part build setting: whether `flutter_test` splits the shared part of its largest direct (or else inherited) dependency out of each test's linked kernel.",
                default = Label("//flutter:flutter_test_part"),
                providers = [BuildSettingInfo],
            ),
            "_test_snapshot_kind": attr.label(
                doc = "The //flutter:test_snapshot_kind build setting: what the flutter_test framework snapshot holds.",
                default = Label("//flutter:test_snapshot_kind"),
                providers = [BuildSettingInfo],
            ),
            "_macos_constraint": attr.label(
                doc = "macOS platform constraint value, matched against the target platform.",
                default = "@platforms//os:macos",
            ),
            "_windows_constraint": attr.label(
                doc = "Windows platform constraint value, matched against the target platform.",
                default = "@platforms//os:windows",
            ),
        },
        toolchains = [
            "@rules_flutter//flutter:toolchain_type",
        ] + MODULAR_KERNEL_TOOLCHAINS,
        doc = "Compiles each DartInfo library in a dependency closure into a modular .flutter.kmod directory.",
    )

flutter_kernel_module_aspect = _module_aspect({})
flutter_app_kernel_module_aspect = _module_aspect(_TRACK_ATTR | _EMBED_SOURCES_ATTR | _DEBUG_MODULES_ATTR)

# A debug web application's modules. They record what they read of the environment and are fixed up for the
# application, as `flutter_application`'s are.
flutter_web_module_aspect = _module_aspect(_TRACK_ATTR | _DEBUG_MODULES_ATTR | _WEB_MODULES_ATTR)

def _entry_point_in_lib(sources, packages):
    """An entry module's sources, its entry point named as the front end names it.

    The front end calls a file in the `lib/` of a package it knows by its
    `package:` URI, and the module compiler looks the entry point up by the URI
    it was given. The entry point may lie in another package's `lib/` than the
    program's own: an app's `main`, or a test's bootstrap in a Bazel package
    inside a `lib/`.

    Args:
      sources: The entry module's `struct(uri, file)` list, its entry point first.
      packages: The program's `DartPackageInfo` records.

    Returns:
      `sources`, with the first one's URI changed when its file lies in the
      `lib/` of one of `packages`.
    """
    main = sources[0]
    if main.file == None or main.uri.startswith("package:"):
        return sources
    name = package_of_source(main.file.short_path, packages)
    for pkg in packages:
        if pkg.package_name == name:
            uri = app_main_package_uri(name, pkg.lib_root, main.file.short_path)
            return [struct(uri = uri, file = main.file)] + sources[1:]
    return sources

def _compile_flutter_entry_module(
        ctx,
        tools,
        sources,
        packages,
        dep_kernels,
        entry_name,
        platform_dill,
        frontend_flags = [],
        native_assets = None,
        version_defines = None,
        closure_root_files = None,
        env = None,
        target = "flutter"):
    """Compiles one Flutter entry module against dependency outlines.

    Shared by the built-in test/app compiles below and the public custom-kernel
    functions: the entry module sees only the dependency outlines (never their
    sources), so a body-only edit to a library recompiles that library's module
    plus the entry/link actions — never the whole program. `frontend_flags` are the entry's extra
    frontend flags (`--track-widget-creation` for a tracking application).

    The entry compiles with the environment its `deps` were configured with (`entry_dart_env`), so it and every
    dependency module see the same defines. A value may hold a comma. `native_assets` is the program's
    native-assets mapping, which the entry embeds as `frontend_server --native-assets` embeds it in a whole program.
    `version_defines` is an application's version defines File (`app_version_outputs`), read after its own.
    """
    env = _with_version_defines(env if env != None else entry_dart_env(ctx), version_defines)
    dep_outline_closure = depset(
        order = "postorder",
        transitive = [k.transitive_koutlines for k in dep_kernels],
    )
    cross_pkg_srcs = depset(
        transitive = [k.cross_pkg_srcs for k in dep_kernels],
    )
    entry = ctx.actions.declare_directory(entry_name)
    flutter_kernel_module_action(
        ctx = ctx,
        tools = tools,
        module = struct(
            sources = _entry_point_in_lib(sources, packages),
            # The compiler writes the config from `--record`s, keeping the first record of each name as
            # `first_per_package` does, so no JSON is formatted here. It writes nothing for no record.
            packages = (packages, depset()) if packages else [],
            dep_kmods = dep_outline_closure,
            output = entry,
            koutline = None,
            extra_inputs = cross_pkg_srcs,
            closure_root_files = closure_root_files if closure_root_files != None else [getattr(k, "koutline", None) for k in dep_kernels if getattr(k, "koutline", None) != None],
            closure_excluded = depset(
                transitive = [k.closure_excluded for k in dep_kernels],
            ),
            dep_library_digests = dep_library_digests(dep_kernels),
        ),
        options = _flutter_module_options(
            env,
            platform_dill,
            False,
            frontend_flags,
            native_assets = native_assets,
            sdk_defines = _toolchain_sdk_defines(ctx),
            target = target,
        ),
    )
    return entry

def _link_flutter_test_entry_module(ctx, dep_kernels, entry, output, part = None, part_output = None, texts = None):
    """Links a test entry module, delta-linking against the flutter_test base dill.

    Returns `(base_dill, part_output)`: the base dill linked against (or `None`)
    and the `.part` output File (or `None` when no shared part is used).
    Shared by the built-in test compile below and the public custom test kernel.
    """
    dep_closure = depset(
        order = "postorder",
        transitive = [k.transitive_kmods for k in dep_kernels],
    )
    base_dill, base_keys, base_kmods = _find_dep_base_dill(dep_kernels)
    use_part = part != None and part_output != None
    part_kwargs = {"part": part, "part_output": part_output} if use_part else {}
    kernel_link_action(
        ctx,
        _without_base_kmods(dep_closure, base_dill, base_keys, base_kmods),
        entry,
        output,
        base_keys = base_keys,
        **(part_kwargs | _text_kwargs(texts))
    )
    return base_dill, (part_output if use_part else None)

def flutter_closure_packages(deps):
    """The package records of a program's closure, read once.

    A program (a terminal rule) needs its closure's records for its package
    config, its agreement check and its modular-consistency check. This
    expands them once. When every name appears once, which is the common
    case, the records already are one per name and agree, so
    `collect_packages`' merge is the identity and is skipped; otherwise it
    runs as before.

    Args:
      deps: The program's dependency Targets, each providing `DartInfo`.

    Returns:
      `struct(raw, packages, names)`: `raw` the records in closure order with
      duplicates, `packages` the merged records (`collect_packages`), and
      `names` a dict of every package name in the closure.
    """

    # lint-allow: depset-flatten terminal: a program reads its closure's package records once
    raw = depset(transitive = [dep[DartInfo].transitive_packages for dep in deps]).to_list()
    names = {pkg.package_name: True for pkg in raw}
    packages = raw if len(names) == len(raw) else collect_packages(deps)
    return struct(raw = raw, packages = packages, names = names)

def _no_shared_source(own_paths, owned):
    """Whether no own source is listed by a library and no source by two: `duplicated_source_owners` is None then.

    `owned` holds distinct `(label, short_path)` pairs, so each path having
    one owner is each path appearing once. One pass, instead of the per-path
    owner sets the precise check builds.
    """
    paths = {path: True for _, path in owned}
    if len(paths) != len(owned):
        return False
    for path in own_paths:
        if path in paths:
            return False
    return True

def flutter_module_tools(ctx, flutter_sdk_info, own_files, packages, what = None, closure = None, way_out = None):
    """The kernel tools a debug Flutter program compiles its entry module with, failing when it cannot.

    A debug `flutter_test`, `flutter_application` and `flutter_kernel_target`
    compile their entry module against the closure's outlines and link the
    modules; there is no other way to build their kernel. Every shape that
    cannot fails here at analysis, naming the target and each reason.

    Args:
      ctx: The rule context.
      flutter_sdk_info: `FlutterSdkInfo` from the active Flutter toolchain.
      own_files: The target's own `.dart` files (`[ctx.file.main] + ctx.files.srcs`), `main` first.
        A `main` that a library in `deps` lists is that library's, not the target's
        (`entry_point_library`): the entry module takes it from the library's module.
      packages: The synthesized `DartPackageInfo` list for the target.
      what: Optional name of the calling function, for a custom rule's message.
      closure: The `flutter_closure_packages` of `deps`, when the caller has it; read here otherwise.
      way_out: Optional sentence below the reasons: how the target builds without modules.

    Returns:
      The kernel tools struct from `flutter_kernel_tools_for`.
    """
    who = "%s (%s)" % (ctx.label, what) if what else str(ctx.label)
    deps = module_deps_of(ctx)
    if flutter_sdk_info == None or flutter_sdk_info.platform_kernel_dill == None:
        fail("%s compiles Flutter kernel modules, which needs a Flutter toolchain with a debug platform kernel (`platform_kernel_dill`)." % who)
    tools = required_flutter_kernel_tools(ctx, flutter_sdk_info)

    reasons = []
    infos = [dep[FlutterKernelModuleInfo] if FlutterKernelModuleInfo in dep else None for dep in deps]
    missing = [str(dep.label) for dep, info in zip(deps, infos) if info == None]
    if missing:
        reasons.append("%s carry no Flutter kernel module: put them under `deps` with `flutter_kernel_module_aspect` applied" % ", ".join(missing))
    dep_kernels = [info.kernel_info for info in infos if info != None]
    not_modular = [k for k in dep_kernels if not k.modular]
    if not_modular:
        reasons.append(getattr(not_modular[0], "not_modular", None) or "a dependency compiles no module")

    # The merged records name one root per package; the closure's own records may not, when two branches below
    # disagree, which each library's module checks only across its direct edge.
    if closure == None:
        closure = flutter_closure_packages([dep for dep in deps if DartInfo in dep])

    # With every name once, the closure's records can only disagree on the root package, which the merged
    # records (and `synthesize_app_package`'s foreign-root check) already answer.
    split = len(closure.names) != len(closure.raw)

    # Expanded only when a source can have two owners, or a message names who owns a root.
    owned = depset(transitive = [k.owned for k in dep_kernels])

    # A message names who brings each root in: the program for its own sources, else a library owning one under it.
    own_owned = [(str(ctx.label), f.short_path) for f in own_files]

    # lint-allow: depset-flatten a failing program only: the message names a library owning a source under the root
    find_owner = lambda root: _root_owner(own_owned, root) or _root_owner(owned.to_list(), root)

    # A dependency that compiles no module has said why (a two-roots conflict under it among the reasons), and
    # carries no owned sources to name the roots by: its reason stands alone.
    for records in ([] if not_modular else [packages] + ([closure.raw] if split else [])):
        if not kernel_packages_consistent(records):
            reasons.append(
                _two_roots_reason([(pkg, None) for pkg in records], find_owner) or
                "one package of its closure has two roots, or two packages sit at the workspace root: a package config names one root per package",
            )
            break

    # Read only when a source has two owners (`duplicated_source_owners` takes a depset).
    edges = depset(transitive = [k.edges for k in dep_kernels])

    # A `main` that a library in `deps` lists is that library's: the entry takes it from the library's module.
    main = own_files[0] if own_files else None
    entry_point = entry_point_library(main, deps)
    own_paths = [f.short_path for f in own_files if entry_point == None or f != entry_point.file]
    duplicate = None

    # A clean closure answers from its owner keys that no source has two owners; only another closure, or an own
    # source in a closure package's `lib/`, expands every source of the closure.
    if shared_source_scan_needed([dep[DartInfo] if DartInfo in dep else None for dep in deps], own_paths):
        # lint-allow: depset-flatten terminal: a program whose closure is not clean checks once that no source has two owners
        owned_list = owned.to_list()
        if not _no_shared_source(own_paths, owned_list):
            duplicate = duplicated_source_owners(own_paths, owned_list, edges)
    if duplicate != None:
        reasons.append(duplicated_source_message(duplicate, str(ctx.label), main))
    if reasons:
        fail("%s compiles Flutter kernel modules, and cannot:\n%s%s" % (who, "\n".join(["  - " + r for r in reasons]), "\n" + way_out if way_out else ""))
    return tools

def compile_flutter_modular_test_kernel(
        ctx,
        flutter_sdk_info,
        tools,
        bootstrap,
        staged_comparator,
        lib_root,
        packages,
        output,
        native_assets = None,
        version_defines = None):
    """Compiles a `flutter_test`'s entry module and links it with dependency modules.

    Compiles against the debug `platform_kernel_dill` without product defines so
    The module compiler preserves `AssertStatement` and `AssertInitializer` nodes in
    both `.flutter.kmod` / `.flutter.koutline` and `.flutter_entry.kmod` (matching
    `--enable-asserts` in a whole-program `-c dbg` compile), which fire at runtime
    under `flutter_tester --enable-checked-mode`.

    Args:
      ctx: The `flutter_test` rule context.
      flutter_sdk_info: `FlutterSdkInfo` from the active Flutter toolchain.
      tools: The kernel tools struct returned by `flutter_module_tools`.
      bootstrap: The generated `<name>_bootstrap.dart` File (entry point).
      staged_comparator: Optional staged `<name>.golden_comparator.dart` File.
      lib_root: The test package's `lib_root` from `derive_lib_root`.
      packages: The synthesized `DartPackageInfo` list for the test.
      output: The linked `.dill` File to produce.
      native_assets: The test's native-assets mapping (`native_assets.json`), embedded in the entry, or None.
      version_defines: The test's `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER` defines file
        (`app_version_outputs`), read by the entry module only, or None.

    Returns:
      `(base_dill, part, whole_output)`: the `base_dill` File from the
      transitive SDK packages if present (or `None`), the `.part` File when a
      shared part is used (or `None`), and the whole-program kernel File (equal
      to `output` when no part is used, or a separate file linked without the
      part for the `test_kernel` output group).
    """
    sources = [
        struct(uri = app_scheme_location(bootstrap).uri, file = bootstrap),
    ]
    if staged_comparator != None:
        sources.append(struct(uri = app_scheme_location(staged_comparator).uri, file = staged_comparator))
    sources.append(struct(
        uri = app_main_location(ctx.attr.package_name, lib_root, ctx.file.main).uri,
        file = ctx.file.main,
    ))
    for f in ctx.files.srcs:
        if f == ctx.file.main:
            continue
        sources.append(struct(
            uri = app_main_location(ctx.attr.package_name, lib_root, f).uri,
            file = f,
        ))

    # A `main` a library in `deps` lists comes from that library's module; the bootstrap imports it.
    sources = entry_sources_from_library(sources, entry_point_library(ctx.file.main, module_deps_of(ctx)))

    dep_infos = [
        dep[FlutterKernelModuleInfo]
        for dep in module_deps_of(ctx)
        if FlutterKernelModuleInfo in dep
    ]
    dep_kernels = [info.kernel_info for info in dep_infos]
    entry = _compile_flutter_entry_module(
        ctx,
        tools,
        sources,
        packages,
        dep_kernels,
        ctx.label.name + ".flutter_entry.kmod",
        flutter_sdk_info.platform_kernel_dill,
        [TRACK_WIDGET_CREATION_FLAG] if ctx.attr.tracked else [],
        native_assets = native_assets,
        version_defines = version_defines,
        closure_root_files = direct_dep_root_files(dep_infos),
    )
    part = _shared_test_part(ctx, dep_infos, ctx.attr.defines)
    part_output = ctx.actions.declare_file(ctx.label.name + ".part") if part != None else None
    texts = _test_texts(ctx, _closure_texts(dep_infos))
    base_dill, used_part = _link_flutter_test_entry_module(ctx, dep_kernels, entry, output, part = part, part_output = part_output, texts = texts)
    whole_output = output
    if used_part != None:
        # `test_kernel` is always a whole program (complete without a shared
        # part); Bazel runs this second link only when that output group is built.
        whole_output = ctx.actions.declare_file(ctx.label.name + ".whole.dill")
        _link_flutter_test_entry_module(ctx, dep_kernels, entry, whole_output, texts = texts)
    return base_dill, used_part, whole_output

def _member_own_sources(member):
    """Returns deduplicated own `File`s compiled by a group member."""
    own = []
    seen = {}
    if not member.main_in_library:
        own.append(member.main_file)
        seen[member.main_file] = True

    # lint-allow: depset-flatten terminal: flutter_test_group compiles member sources
    srcs = member.srcs.to_list() if type(member.srcs) == "depset" else member.srcs
    for f in srcs:
        if f == member.test_config_file or f in seen:
            continue
        seen[f] = True
        own.append(f)
    return own

def _connected_member_components(own_files_by_member):
    """Partitions member indices into connected components sharing any source file."""
    n = len(own_files_by_member)
    file_to_members = {}
    for i in range(n):
        for f in own_files_by_member[i]:
            if f not in file_to_members:
                file_to_members[f] = []
            file_to_members[f].append(i)
    visited = {}
    components = []
    for start in range(n):
        if start in visited:
            continue
        visited[start] = True
        queue = [start]
        comp = []
        for _ in range(n):
            if not queue:
                break
            cur = queue.pop(0)
            comp.append(cur)
            for f in own_files_by_member[cur]:
                for nxt in file_to_members.get(f, []):
                    if nxt not in visited:
                        visited[nxt] = True
                        queue.append(nxt)
        components.append(sorted(comp))
    return components

def compile_flutter_test_group_kernel(
        ctx,
        flutter_sdk_info,
        tools,
        bootstrap,
        staged_comparator,
        packages,
        members,
        output,
        defines,
        track_widget_creation = False,
        member_packages = None):
    """Compiles member sources as modules + outlines under the group's name, then compiles and links the group entry.

    Each member `flutter_test` stays untouched on its own; members that share
    any compiled source file (including one member's `main` in another's
    `srcs`) are merged into one connected-component module so each library is
    compiled exactly once. Unrelated members keep their own modules. The
    shared `flutter_test_config.dart` is compiled once in the entry.

    Args:
      ctx: The `flutter_group_test` rule context.
      flutter_sdk_info: `FlutterSdkInfo` from the active Flutter toolchain.
      tools: Kernel tools struct from `required_flutter_kernel_tools`.
      bootstrap: The generated `<name>_bootstrap.dart` File.
      staged_comparator: Optional staged golden comparator File.
      packages: Merged `DartPackageInfo` list across all members.
      members: List of `FlutterTestSuiteInfo` structs.
      output: The linked `.dill` File to produce.
      defines: The members' shared `defines` list.
      track_widget_creation: Whether the members track widget creation.
      member_packages: Optional list of per-member merged `DartPackageInfo` lists.

    Returns:
      `(base_dill, used_part)`: the `base_dill` File (or None) and the `.part`
      output File (or None).
    """
    extra_defines = ctx.attr._extra_dart_defines[BuildSettingInfo].value
    sdk_defines = _toolchain_sdk_defines(ctx)

    dep_infos = []
    seen_info = {}
    for member in members:
        for info in member.dep_infos:
            key = info.kernel_info.koutline or info.kernel_info.kmod
            if key not in seen_info:
                seen_info[key] = True
                dep_infos.append(info)

    dep_kernels = [info.kernel_info for info in dep_infos]
    own_files_by_member = [_member_own_sources(member) for member in members]
    components = _connected_member_components(own_files_by_member)

    member_kernels = []
    for comp in components:
        comp_sources = []
        seen_src = {}
        comp_dep_infos = []
        seen_dep = {}
        comp_packages = []
        seen_pkg = {}
        for idx in comp:
            member = members[idx]
            for f in own_files_by_member[idx]:
                if f not in seen_src:
                    seen_src[f] = True
                    comp_sources.append(struct(
                        uri = app_main_location(member.package_name, member.lib_root, f).uri,
                        file = f,
                    ))
            for info in member.dep_infos:
                key = info.kernel_info.koutline or info.kernel_info.kmod
                if key not in seen_dep:
                    seen_dep[key] = True
                    comp_dep_infos.append(info)
            pkgs = member_packages[idx] if member_packages != None else packages
            for pkg in pkgs:
                if pkg.package_name and pkg.package_name not in seen_pkg:
                    seen_pkg[pkg.package_name] = True
                    comp_packages.append(pkg)
        if not comp_sources:
            continue

        lead = members[comp[0]]
        stem = "%s.m%d" % (ctx.label.name, comp[0])
        member_kmod = ctx.actions.declare_directory(stem + ".kmod")
        member_koutline, member_koutline_raw = _declare_outline(ctx, stem, ctx.label)
        member_dep_kernels = [info.kernel_info for info in comp_dep_infos]
        member_dep_outlines = depset(
            order = "postorder",
            transitive = [k.transitive_koutlines for k in member_dep_kernels],
        )
        member_dep_kmods = depset(
            order = "postorder",
            transitive = [k.transitive_kmods for k in member_dep_kernels],
        )
        member_cross_pkg = depset(
            transitive = [k.cross_pkg_srcs for k in member_dep_kernels],
        )
        member_excluded_in = depset(
            transitive = [k.closure_excluded for k in member_dep_kernels],
        )
        member_env = _with_version_defines(
            struct(defines = list(lead.defines) + list(extra_defines), flagfile = None),
            lead.version_defines,
        )
        member_flags = [TRACK_WIDGET_CREATION_FLAG] if lead.track_widget_creation else []
        member_excluded = flutter_kernel_module_action(
            ctx = ctx,
            tools = tools,
            module = struct(
                sources = _entry_point_in_lib(comp_sources, comp_packages),
                packages = (comp_packages, depset()) if comp_packages else [],
                dep_kmods = member_dep_outlines,
                output = member_kmod,
                koutline = member_koutline_raw or member_koutline,
                extra_inputs = member_cross_pkg,
                closure_root_files = direct_dep_root_files(comp_dep_infos),
                closure_excluded = member_excluded_in,
                dep_library_digests = dep_library_digests(member_dep_kernels),
            ),
            options = _flutter_module_options(
                member_env,
                flutter_sdk_info.platform_kernel_dill,
                True,
                member_flags,
                sdk_defines = sdk_defines,
                embed_sources = True,
            ),
        )
        if member_koutline_raw != None:
            _publish_outline(ctx, member_koutline_raw, member_koutline)
        member_kernels.append(struct(
            kmod = member_kmod,
            koutline = member_koutline,
            transitive_kmods = depset(order = "postorder", direct = [member_kmod], transitive = [member_dep_kmods]),
            transitive_koutlines = depset(order = "postorder", direct = [member_koutline], transitive = [member_dep_outlines]),
            cross_pkg_srcs = member_cross_pkg,
            closure_excluded = depset(direct = [member_excluded], transitive = [member_excluded_in]),
            library_digests = None,
        ))

    first = members[0]
    sources = [struct(uri = app_scheme_location(bootstrap).uri, file = bootstrap)]
    if staged_comparator != None:
        sources.append(struct(uri = app_scheme_location(staged_comparator).uri, file = staged_comparator))
    if first.test_config_file != None:
        sources.append(struct(
            uri = app_main_location(first.package_name, first.lib_root, first.test_config_file).uri,
            file = first.test_config_file,
        ))

    all_kernels = dep_kernels + member_kernels
    entry = _compile_flutter_entry_module(
        ctx,
        tools,
        sources,
        packages,
        all_kernels,
        ctx.label.name + ".flutter_entry.kmod",
        flutter_sdk_info.platform_kernel_dill,
        [TRACK_WIDGET_CREATION_FLAG] if track_widget_creation else [],
        version_defines = first.version_defines,
        closure_root_files = direct_dep_root_files(dep_infos) + [k.koutline for k in member_kernels],
        env = struct(defines = list(defines) + list(extra_defines), flagfile = None),
    )
    part = _shared_test_part(ctx, dep_infos, defines)
    part_output = ctx.actions.declare_file(ctx.label.name + ".part") if part != None else None
    return _link_flutter_test_entry_module(ctx, all_kernels, entry, output, part = part, part_output = part_output, texts = _test_texts(ctx, _closure_texts(dep_infos)))

def flutter_closure_tracked(ctx):
    """Whether the closure of `module_deps_of(ctx)` holds `flutter`, and if so whether it tracks widget creation.

    Args:
      ctx: The rule context.

    Returns:
      `None` when the closure has no `flutter` module, or a `bool` (`True` when
      the closure's `flutter` module compiled with `--track-widget-creation`).
    """
    for d in module_deps_of(ctx):
        if FlutterKernelModuleInfo in d:
            tracked = getattr(d[FlutterKernelModuleInfo], "flutter_tracked", None)
            if tracked != None:
                return tracked
    return None

def _declare_flavour_library_digests(ctx, stem, koutline, shared_digests):
    """Declares a single `.klib` TreeArtifact for a flavour fix-up instead of per-source files.

    Flavour fix-ups copy or write digests only for `fixupReason` directory checks
    (and do not write per-flavour `.unused_inputs`), so one directory artifact
    replaces all per-source `.klib/*` `DerivedArtifact`s per module per flavour.
    """
    klib_dir = ctx.actions.declare_directory(stem + ".klib")
    return struct(
        koutline = koutline,
        root = klib_dir.path,
        dir = klib_dir,
        keys = shared_digests.keys,
        shards = shared_digests.shards,
        files = [klib_dir],
        inputs = depset([klib_dir]),
    )

def _flavour_fixup(ctx, node, part, env, dep_outlines, deps):
    """Registers the per-flavour fix-up of one shared module (`flavour_module_kernels`).

    Args:
        ctx: The application's rule context.
        node: The module's recipe.
        part: The module's recipe part (`node.part`).
        env: The flavour's environment (`entry_dart_env`).
        dep_outlines: The flavour's outline closure of the module's dependencies.
        deps: The flavour's struct of each direct dependency.

    Returns:
        struct(kmod, koutline, excluded, marker, library_digests).
    """
    stem = "%s.flavour/%s/%s/%s" % (ctx.label.name, node.label.repo_name or "_main", node.label.package or "_", part.stem)
    kmod = ctx.actions.declare_directory(stem + part.world.extension)
    koutline, koutline_raw = _declare_outline(ctx, stem, node.label)
    marker = ctx.actions.declare_file(stem + ".fixup")
    library_digests = _declare_flavour_library_digests(ctx, stem, koutline, part.shared.library_digests) if part.shared.library_digests != None else None
    digest_deps = [d for d in deps if d.library_digests != None]
    excluded = flutter_kernel_module_action(
        ctx = ctx,
        tools = node.tools,
        module = struct(
            sources = list(part.sources),
            packages = (list(part.records[0]), part.records[1]),
            dep_kmods = dep_outlines,
            output = kmod,
            koutline = koutline_raw or koutline,
            extra_inputs = None,
            library_digests = library_digests,
            dep_library_digests = [d.library_digests for d in digest_deps],
            fixup = struct(
                shared = part.shared,
                marker = marker,
                deps = depset(order = "postorder", transitive = [d.fixup_deps for d in deps]),
                dep_digests = [(d.library_digests.koutline, d.shared_digests) for d in digest_deps],
                inputs = depset(
                    [part.shared.kmod, part.shared.koutline, part.shared.excluded, part.shared.unused, part.shared.env_record],
                    transitive = [d.markers for d in deps] +
                                 [d.shared_digests.inputs for d in digest_deps] +
                                 ([part.shared.library_digests.inputs] if part.shared.library_digests != None else []),
                ),
            ),
        ),
        options = _flutter_module_options(
            env,
            part.world.platform_dill,
            True,
            list(part.frontend_flags),
            list(part.extra_defines),
            sdk_defines = list(part.sdk_defines),
            unused_inputs = False,
            embed_sources = getattr(part, "embed_sources", False),
            env_keys = getattr(part, "env_keys", None),
            target_label = getattr(part, "target_label", ""),
            target = part.world.target,
        ),
    )
    if koutline_raw != None:
        _publish_outline(ctx, koutline_raw, koutline)
    return struct(kmod = kmod, koutline = koutline, excluded = excluded, marker = marker, library_digests = library_digests)

def warn_of_whole_flutter(ctx, nodes, version_defines, warn = print):
    """Tells an application that its flavor or version compiles all of `package:flutter` again.

    A version may stand in the pubspec, which no analysis reads, so an application without one is told too: the
    text says whom it concerns.

    Args:
        ctx: The application's rule context.
        nodes: The recipes of the application's modules.
        version_defines: The application's version defines File, or None.
        warn: `print`, replaceable for tests.
    """
    if version_defines == None and not effective_flavor(ctx):
        return
    for label in [node.label for node in nodes if node.whole_flutter]:
        warn(("WARNING: %s: this Flutter SDK's package:flutter is one target, so an application with a flavor or a " +
              "version compiles all of it again. An application without them loses nothing. The BUILD.bazel file " +
              "of %s says why.") % (ctx.label, label))

def _escape_query(text):
    return "".join([c if (c.isalnum() or c == "_" or c == "-") else "." for c in text.elems()])

def _query_pattern(label):
    pkg = label.package
    if pkg == "_test_vm" or pkg.startswith("_test_vm/") or pkg.endswith("/_test_vm") or "/_test_vm/" in pkg:
        return None
    target = _escape_query(pkg + ":" + label.name)
    if label.repo_name:
        return "^@@?%s//%s$" % (_escape_query(label.repo_name), target)
    return "^(@@)?//%s$" % target

def _refuse_two_builds(ctx, infos, nodes):
    """Fails for the uppermost library that the application reaches in two configurations.

    What is below that library is mostly in two configurations with it, down to `package:flutter`, which the user did
    not build twice.
    """
    seen = {}
    one = None
    other = None
    for node in nodes:
        if node.part == None:
            continue
        if node.id in seen:
            one, other = seen[node.id], node
        seen[node.id] = node
    ways = [str(ctx.label)] if one.id in [i.recipe_id for i in infos] else []
    ways += sorted({str(n.label): True for n in nodes if one.id in n.dep_ids})
    pattern = _query_pattern(one.label)
    app = str(ctx.label)
    if app.startswith("@@//"):
        app = app[2:]
    if pattern:
        # `bazel query`, not `cquery`: this fail() stops analysis of `app`, so `cquery` returns no paths.
        query = "\n  bazel query --noimplicit_deps \"allpaths(%s, filter('%s', deps(%s)))\"" % (app, pattern, app)
    else:
        query = ""
    fail(("%s: this debug app has two builds of %s, and a program can hold one:\n  %s\n  %s\n" +
          "Set the option for the whole program (its flag on the command line or in .bazelrc) instead of on one way; " +
          "otherwise take the transition off, or put it on every way to the library. These lead to it, directly or " +
          "through a rule that hands it on: %s.%s") % (
        ctx.label,
        one.label,
        one.part.shared.kmod.root.path,
        other.part.shared.kmod.root.path,
        ", ".join(ways),
        query,
    ))

def flavour_module_kernels(ctx, infos, version_defines = None):
    """An application's debug modules for its flavour, fixed up from the shared ones.

    An application's debug modules compile once, without its environment (its defines, flavor and `dart_defines`),
    on `module_deps`, and every flavour shares them. Each records what its compile read of the environment. Per
    flavour, each module is fixed up, in the closure's order: a module that read no key the flavour sets otherwise,
    and used nothing of a dependency the flavour compiled again that changed, is copied (its bytes are what it
    compiles to in the flavour); any other compiles again with the flavour's environment, exactly as without
    sharing. The app's version defines (`FLUTTER_BUILD_NAME`, `FLUTTER_BUILD_NUMBER`) are part of its environment:
    the modules compile without them.

    The libraries of `package:flutter` that read the flavor or the version (`appFlavor`, `appBuildName`) are a
    target of their own (`app_env_libraries`), which every flavor and version compiles again; the others are
    copied. An SDK whose `package:flutter` is one target compiles all of it again, and the application says so.

    Args:
        ctx: The application's rule context.
        infos: The `FlutterKernelModuleInfo` of each module dependency.
        version_defines: The app's version defines File (`app_version_outputs`), or None.

    Returns:
        A struct per entry of `infos`: `transitive_koutlines` and `transitive_kmods` of the flavour.
    """
    env = _with_version_defines(entry_dart_env(ctx), version_defines)

    # lint-allow: depset-flatten terminal: an application fixes up each module of its closure for its flavour, once
    nodes = depset(order = "postorder", transitive = [i.recipes for i in infos]).to_list()
    warn_of_whole_flutter(ctx, nodes, version_defines)
    done = {}
    built = {}
    for node in nodes:
        if node.part != None:
            if node.id in built:
                _refuse_two_builds(ctx, infos, nodes)
            built[node.id] = True
        deps = [done[d] for d in node.dep_ids]
        dep_outlines = depset(order = "postorder", transitive = [d.transitive_koutlines for d in deps])
        dep_kmods = depset(order = "postorder", transitive = [d.transitive_kmods for d in deps])
        fixup_deps = depset(order = "postorder", transitive = [d.fixup_deps for d in deps])
        markers = depset(transitive = [d.markers for d in deps])
        if node.part == None:
            done[node.id] = struct(
                transitive_koutlines = dep_outlines,
                transitive_kmods = dep_kmods,
                fixup_deps = fixup_deps,
                markers = markers,
                library_digests = None,
                shared_digests = None,
            )
            continue
        fixed = _flavour_fixup(ctx, node, node.part, env, dep_outlines, deps)
        done[node.id] = struct(
            transitive_koutlines = depset(order = "postorder", direct = [fixed.koutline], transitive = [dep_outlines]),
            transitive_kmods = depset(order = "postorder", direct = [fixed.kmod], transitive = [dep_kmods]),
            fixup_deps = depset(
                order = "postorder",
                direct = [struct(outline = fixed.koutline, marker = fixed.marker, shared_outline = node.part.shared.koutline)],
                transitive = [fixup_deps],
            ),
            markers = depset([fixed.marker], transitive = [markers]),
            library_digests = fixed.library_digests,
            shared_digests = node.part.shared.library_digests,
        )
    return [done[i.recipe_id] for i in infos]

def _flavour_dep_kernels(ctx, infos, version_defines):
    """What an application's entry compiles against and its program holds: the modules fixed up for its flavour."""
    return [
        struct(
            transitive_koutlines = flavour.transitive_koutlines,
            transitive_kmods = flavour.transitive_kmods,
            cross_pkg_srcs = info.kernel_info.cross_pkg_srcs,
            closure_excluded = info.kernel_info.closure_excluded,
        )
        for flavour, info in zip(flavour_module_kernels(ctx, infos, version_defines), infos)
    ]

def compile_flutter_web_modules(ctx, tools, lib_root, packages, bootstrap, generated = [], platform_dill = None, version_defines = None):
    """Compiles a debug web application's entry module, and fixes the modules of its closure up for it.

    Args:
      ctx: The rule context. Its `module_deps` carry `flutter_web_module_aspect`.
      tools: The kernel tools struct returned by `flutter_module_tools`.
      lib_root: The app package's `lib_root` from `derive_lib_root`.
      packages: The `DartPackageInfo` records of the program, its own first.
      bootstrap: The generated `.dart` File with the program's `main`, which starts the engine and the
        application's own `main`.
      generated: More generated sources, as `struct(uri, file)`.
      platform_dill: The outline of the web's `dart:` libraries.
      version_defines: The application's version defines File (`app_version_outputs`), or None.

    Returns:
      `struct(modules, entry)`: a postorder depset of the module directories, the entry's last, and the import
      URI of the library that holds `main`.
    """
    main = ctx.file.main
    sources = entry_sources_from_library(
        [
            struct(uri = app_main_location(ctx.attr.package_name, lib_root, f).uri, file = f)
            for f in [main] + [f for f in ctx.files.srcs if f != main]
        ],
        entry_point_library(main, module_deps_of(ctx)),
    )
    sources = _entry_point_in_lib(
        [struct(uri = app_scheme_location(bootstrap).uri, file = bootstrap)] + sources + generated,
        packages,
    )
    dep_kernels = _flavour_dep_kernels(
        ctx,
        [dep[FlutterKernelModuleInfo] for dep in module_deps_of(ctx)],
        version_defines,
    )
    world = _module_world(platform_dill, web = True)
    entry = _compile_flutter_entry_module(
        ctx,
        tools,
        sources,
        packages,
        dep_kernels,
        ctx.label.name + ".flutter_entry.web" + world.extension,
        platform_dill,
        [TRACK_WIDGET_CREATION_FLAG] if ctx.attr.tracks_modules else [],
        version_defines = version_defines,
        closure_root_files = [],
        target = world.target,
    )
    return struct(
        modules = depset([entry], transitive = [k.transitive_kmods for k in dep_kernels], order = "postorder"),
        entry = sources[0].uri,
    )

def compile_flutter_modular_app_kernel(
        ctx,
        tools,
        lib_root,
        packages,
        output,
        platform_dill,
        debug = None,
        native_assets = None,
        fixes_up_flavour = False,
        version_defines = None,
        main_file = None,
        extra_srcs = None,
        package_name = None,
        bootstrap = None):
    """Compiles a Flutter kernel target's entry module and links it with dependency modules and `platform_dill`.

    Args:
      ctx: The rule context (`flutter_kernel_target`, etc.).
      tools: The kernel tools struct returned by `flutter_module_tools`.
      lib_root: The app package's `lib_root` from `derive_lib_root`.
      packages: The synthesized `DartPackageInfo` list for the app.
      output: The linked `.dill` File to produce (with `platform_dill` prepended).
      platform_dill: The platform `.dill` File to compile and link against.
      debug: None, or `struct(files, flags)`: the staged agent, native agent and registrant
        Files compiled into the entry module under their constant URIs, and the
        entry's extra frontend flags (`--track-widget-creation`, as the closure's modules carry).
      native_assets: The program's native-assets mapping (`native_assets.json`), embedded in the entry, or None.
      fixes_up_flavour: Whether the modules are an application's shared ones, which its flavour fixes up
        (`flavour_module_kernels`) before the entry compiles against them and the link links them.
      version_defines: The application's version defines File (`app_version_outputs`), or None. The entry and
        the fix-ups read it; give it with `fixes_up_flavour`.
      main_file: Optional entry-point `File` overriding `ctx.file.main`.
      extra_srcs: Optional additional `.dart` `File`s overriding `ctx.files.srcs`.
      package_name: Optional Dart package name overriding `ctx.attr.package_name`.
      bootstrap: Optional generated bootstrap `.dart` `File` compiled as the kernel's entry point
        ahead of `main_file` and `extra_srcs`.
    """
    resolved_main = main_file if main_file != None else ctx.file.main
    resolved_extra = extra_srcs if extra_srcs != None else ctx.files.srcs
    resolved_package = package_name if package_name != None else ctx.attr.package_name
    own = [resolved_main] + [f for f in resolved_extra if f != resolved_main]
    sources = ([struct(uri = app_scheme_location(bootstrap).uri, file = bootstrap)] if bootstrap != None else []) + [
        struct(uri = app_main_location(resolved_package, lib_root, f).uri, file = f)
        for f in own
    ]

    # A `main` a library in `deps` lists is that library's: the entry names it by the library's
    # `package:` URI and the module compiler links it from that library's module.
    sources = entry_sources_from_library(sources, entry_point_library(resolved_main, module_deps_of(ctx)))
    sources += [struct(uri = app_scheme_location(f).uri, file = f) for f in (debug.files if debug else [])]

    infos = [dep[FlutterKernelModuleInfo] for dep in module_deps_of(ctx) if FlutterKernelModuleInfo in dep]
    entry_root_files = [] if fixes_up_flavour else direct_dep_root_files(infos)
    dep_kernels = _flavour_dep_kernels(ctx, infos, version_defines) if fixes_up_flavour else [info.kernel_info for info in infos]
    entry = _compile_flutter_entry_module(
        ctx,
        tools,
        sources,
        packages,
        dep_kernels,
        ctx.label.name + ".flutter_entry.kmod",
        platform_dill,
        debug.flags if debug else [],
        native_assets = native_assets,
        version_defines = version_defines,
        closure_root_files = entry_root_files,
    )
    dep_closure = depset(order = "postorder", transitive = [k.transitive_kmods for k in dep_kernels])
    kernel_link_action(
        ctx,
        dep_closure,
        entry,
        output,
        platform_dill = platform_dill,
        **_text_kwargs(_closure_texts(infos))
    )

FLUTTER_MODULAR_KERNEL_ATTRS = {
    "deps": attr.label_list(
        doc = "DartInfo dependencies, compiled once each by `flutter_kernel_module_aspect`.",
        providers = [DartInfo],
        aspects = [flutter_kernel_module_aspect],
        # The kernel's own `defines` are the closure's configuration, so every module compiles with them.
        cfg = defines_transition,
    ),
    "defines": attr.string_list(
        doc = "Dart environment defines (`KEY=VALUE`) of the kernel: its dependency modules and its entry compile with them, followed by the global `//flutter:extra_dart_defines`. A value may hold a comma.",
        default = [],
    ),
    "_extra_dart_defines": attr.label(
        doc = "The //flutter:extra_dart_defines build setting, appended after the kernel's own `defines`.",
        default = Label("//flutter:extra_dart_defines"),
        providers = [BuildSettingInfo],
    ),
    "_allowlist_function_transition": attr.label(
        doc = "Function-transition allowlist the `deps` edge's platform transition requires.",
        default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
    ),
} | KERNEL_MODULE_ATTRS

FLUTTER_MODULAR_KERNEL_TOOLCHAINS = [
    "@rules_flutter//flutter:toolchain_type",
] + MODULAR_KERNEL_TOOLCHAINS

def _flutter_modular_custom_tools(ctx, deps, own_files, packages, what):
    """Resolves the debug SDK and kernel tools for a custom modular kernel, or fails.

    Every shape the built-in rules refuse fails here with the same reasons
    (see `flutter_module_tools`). A custom kernel takes no native-assets
    mapping, so a closure with code assets (a build hook's output or a
    `dart_code_asset`) fails too.

    Args:
      ctx: The custom rule context. Must merge `FLUTTER_MODULAR_KERNEL_ATTRS`.
      deps: The custom rule's dependency Targets.
      own_files: The entry's own `.dart` Files.
      packages: The `DartPackageInfo` list for the entry compile.
      what: The calling function name, for error messages.

    Returns:
      `(flutter_sdk_info, tools)` usable with `_compile_flutter_entry_module`.
    """
    flutter_toolchain = ctx.toolchains["@rules_flutter//flutter:toolchain_type"]
    flutter_sdk_info = flutter_toolchain.flutter_sdk_info if flutter_toolchain else None
    if collect_native_assets(deps):
        fail("%s: %s takes no native-assets mapping, and its closure has code assets (a build hook's output or a `dart_code_asset`); build the program with `flutter_test` or `flutter_application`, whose entry module embeds the mapping" % (ctx.label, what))
    return flutter_sdk_info, flutter_module_tools(ctx, flutter_sdk_info, own_files, packages, what = what)

def _custom_dep_kernels(ctx, deps, what):
    """Returns the debug `DartKernelInfo` list for a custom kernel's deps, or fails."""
    dep_kernels = [
        dep[FlutterKernelModuleInfo].kernel_info
        for dep in deps
        if FlutterKernelModuleInfo in dep
    ]
    if len(dep_kernels) != len(deps):
        fail("%s: %s needs every dep to carry FlutterKernelModuleInfo (put them under `deps` with `%s` applied); got %d of %d" % (ctx.label, what, "flutter_kernel_module_aspect", len(dep_kernels), len(deps)))
    return dep_kernels

def flutter_modular_test_kernel(ctx, *, test_uri, deps, output, use_base_dill = False):
    """Compiles a custom modular test kernel runnable by `flutter_prebuilt_test`.

    Writes a `flutter_test`-compatible bootstrap importing `test_uri` (plus the
    golden comparator when one is configured), compiles it as an entry module
    against the dependency outlines, and links it — the same protocol the
    built-in `flutter_test` rule's modular path uses. The test runs under the
    prebuilt `flutter_tester` binary with no SDK source needed at runtime.

    By default (`use_base_dill = False`, as in rules_dart's
    `modular_executable_kernel`) the link is complete: every reachable
    dependency module lands in `output`, which runs under
    `flutter_prebuilt_test(dill = ...)` with no `base_dill`. With
    `use_base_dill = True` the kernel delta-links against the `flutter_test`
    base dill instead — a smaller per-test dill sharing one SDK base across
    many tests — and the returned base dill must reach `flutter_prebuilt_test`'s
    `base_dill`, exactly as a `flutter_test` kernel's `test_base_kernel` must:
    the delta is incomplete without it.

    Args:
      ctx: The custom rule context. Must merge `FLUTTER_MODULAR_KERNEL_ATTRS`
        (and `FLUTTER_TEST_BOOTSTRAP_ATTRS` when the caller wants a configurable
        golden comparator) and resolve `FLUTTER_MODULAR_KERNEL_TOOLCHAINS`.
        Pass `ctx.attr.deps` as `deps` so the eligibility check sees the same
        closure the aspect ran over.
      test_uri: The `package:` URI of the test library the bootstrap imports.
      deps: The custom rule's dependency Targets.
      output: The linked test `.dill` File to produce.
      use_base_dill: When True, delta-link against the shared `flutter_test`
        base dill and return it; otherwise link a complete kernel and return
        None.

    Returns:
      The `base_dill` File linked against when `use_base_dill` is True and a
      dependency provides one (`flutter_prebuilt_test`'s `base_dill`), or
      `None` — always `None` with the default complete link.
    """
    bootstrap = ctx.actions.declare_file(ctx.label.name + "_modular_bootstrap.dart")
    staged_comparator = flutter_test_bootstrap_action(ctx, test_uri, bootstrap)
    sources = [
        struct(uri = app_scheme_location(bootstrap).uri, file = bootstrap),
    ]
    own_files = [bootstrap]
    if staged_comparator != None:
        sources.append(struct(uri = app_scheme_location(staged_comparator).uri, file = staged_comparator))
        own_files.append(staged_comparator)
    packages = collect_packages(deps)
    dep_kernels = _custom_dep_kernels(ctx, deps, "flutter_modular_test_kernel")
    flutter_sdk_info, tools = _flutter_modular_custom_tools(
        ctx,
        deps,
        own_files,
        packages,
        "flutter_modular_test_kernel",
    )
    entry = _compile_flutter_entry_module(
        ctx,
        tools,
        sources,
        packages,
        dep_kernels,
        ctx.label.name + ".flutter_entry.kmod",
        flutter_sdk_info.platform_kernel_dill,
        closure_root_files = direct_dep_root_files([d[FlutterKernelModuleInfo] for d in deps if FlutterKernelModuleInfo in d]),
    )
    if use_base_dill:
        base_dill, _ = _link_flutter_test_entry_module(ctx, dep_kernels, entry, output)
        return base_dill
    dep_closure = depset(
        order = "postorder",
        transitive = [k.transitive_kmods for k in dep_kernels],
    )
    kernel_link_action(ctx, dep_closure, entry, output)
    return None

def flutter_modular_app_kernel(ctx, *, main, package_name, srcs, deps, output, use_base_dill = False):
    """Compiles a custom modular app kernel: the app's own sources plus dependency modules.

    Synthesizes the `package:<package_name>/` mapping for `main`/`srcs` (the same
    mapping the built-in app rules build), compiles them as the entry module
    against the dependency outlines, and links everything with the debug
    `platform_kernel_dill` prepended — the same protocol the built-in
    `flutter_kernel_target` modular path uses.

    By default (`use_base_dill = False`, as in rules_dart's
    `modular_executable_kernel`) the link is complete. With `use_base_dill =
    True` the kernel delta-links against a shared base dill when a dependency
    provides one, and the returned base dill must be kept alongside the kernel
    at run time.

    Args:
      ctx: The custom rule context. Must merge `FLUTTER_MODULAR_KERNEL_ATTRS`
        and resolve `FLUTTER_MODULAR_KERNEL_TOOLCHAINS`. Pass `ctx.attr.deps`
        as `deps` so the eligibility check sees the same closure the aspect ran
        over.
      main: The app's entry-point File.
      package_name: The `package:` name `main`/`srcs` are reachable under.
      srcs: The app's own `.dart` Files (may include `main`).
      deps: The custom rule's dependency Targets.
      output: The linked app `.dill` File to produce.
      use_base_dill: When True, delta-link against the shared base dill and
        return it; otherwise link a complete kernel and return None.

    Returns:
      The shared `base_dill` File if `use_base_dill` is True and a dependency
      provides one, or None.
    """
    lib_root = derive_lib_root(ctx.label.workspace_root, ctx.label.package)
    packages = synthesize_app_package(
        ctx.label,
        collect_packages(deps),
        package_name,
        lib_root,
        "",
    )
    sources = [
        struct(
            uri = app_main_location(package_name, lib_root, main).uri,
            file = main,
        ),
    ]
    own_files = [main]
    for f in srcs:
        if f == main:
            continue
        sources.append(struct(
            uri = app_main_location(package_name, lib_root, f).uri,
            file = f,
        ))
        own_files.append(f)
    sources = entry_sources_from_library(sources, entry_point_library(main, deps))
    dep_kernels = _custom_dep_kernels(ctx, deps, "flutter_modular_app_kernel")
    flutter_sdk_info, tools = _flutter_modular_custom_tools(
        ctx,
        deps,
        own_files,
        packages,
        "flutter_modular_app_kernel",
    )
    entry = _compile_flutter_entry_module(
        ctx,
        tools,
        sources,
        packages,
        dep_kernels,
        ctx.label.name + ".flutter_entry.kmod",
        flutter_sdk_info.platform_kernel_dill,
        closure_root_files = direct_dep_root_files([d[FlutterKernelModuleInfo] for d in deps if FlutterKernelModuleInfo in d]),
    )
    dep_closure = depset(
        order = "postorder",
        transitive = [k.transitive_kmods for k in dep_kernels],
    )
    base_dill, base_keys, base_kmods = _find_dep_base_dill(dep_kernels) if use_base_dill else (None, None, depset())
    dep_closure = _without_base_kmods(dep_closure, base_dill, base_keys, base_kmods)
    kernel_link_action(
        ctx,
        dep_closure,
        entry,
        output,
        platform_dill = flutter_sdk_info.platform_kernel_dill,
        base_keys = base_keys,
    )
    return base_dill

def direct_dep_root_files(dep_infos):
    """Returns unique root anchor `File`s from direct deps' `FlutterKernelModuleInfo`s.

    Uses a direct dependency's `koutline` and its `root_anchors`, which name the
    other folders its closure lies in, so every folder of the whole closure has
    a `File` here. At most one is kept per distinct `root.path`, so the list
    grows only with the number of distinct configuration roots, never with the
    number of transitive libraries.

    Args:
        dep_infos: Sequence of `FlutterKernelModuleInfo` (or `None`).

    Returns:
        Deduplicated `list[File]` in first-seen order.
    """
    seen = {}
    out = []
    for info in dep_infos:
        if info == None:
            continue
        kernel = info.kernel_info
        koutline = getattr(kernel, "koutline", None)
        anchors = getattr(info, "root_anchors", ())
        for f in ([koutline] + anchors if anchors else [koutline]):
            if f == None:
                continue
            root = _root_path(f)
            if not root or root in seen:
                continue
            seen[root] = True
            out.append(f)
    return out

def _short_names_are_exact(direct_files):
    """Whether `=<st>|<kind>|<rel>` in a closure file names one folder for every outline.

    The name leaves the first part of a configuration out (`k8-dbg`, `k8-fastbuild`), and the module compiler takes
    a `--closure-root` with the same rest. Where a transition builds part of a closure in another mode, two folders
    leave the same rest (`k8-dbg/bin` and `k8-fastbuild/bin`): the closure file then holds whole paths.

    Args:
        direct_files: The `closure_root_files` of the module: a File in each folder its closure lies in.
    """
    roots = {}
    for f in direct_files:
        root = _root_path(f) if f != None else ""
        if not root:
            continue
        _, st, rest = root.partition("-ST-")
        short = st + rest if st else root.rpartition("/")[2]
        if roots.setdefault(short, root) != root:
            return False
    return True

def _closure_root_files(closure_file, direct_files):
    """Returns unique root representative `File`s from `direct_files`, falling back to `[closure_file]`.

    Direct dependencies' outlines are used without appending `closure_file` when
    any exist: the entry of a debug `flutter_application` for a phone sits in
    the phone's configuration while its `module_deps` sit in the host's, and
    appending the entry's root would let `_resolveClosureMod` match the
    outlines of the closure against it. When `direct_files` has no file with a
    root (no deps, facade-only deps with `koutline = None`, or
    `fixes_up_flavour` structs without `koutline`), falls back to `[closure_file]`.
    """
    seen = {}
    out = []
    for f in direct_files:
        if f == None:
            continue
        root = _root_path(f)
        if not root or root in seen:
            continue
        seen[root] = True
        out.append(f)
    if out:
        return out
    return [closure_file] if closure_file != None else []

def _root_path(f):
    return getattr(getattr(f, "root", None), "path", "")
