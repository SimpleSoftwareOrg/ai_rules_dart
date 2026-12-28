"""Implementation of the flutter_library rule."""

load("@rules_dart//dart:providers.bzl", "DartCodeAssetInfo", "DartInfo")
load("@rules_dart//dart:utils.bzl", "dart_info", "derive_lib_root", "derive_package_name")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:utils.bzl", "BUILD_HOOK_ATTRS", "BUILD_HOOK_FRAGMENTS", "MODULAR_KERNEL_TOOLCHAINS", "READ_ENV_ATTRS", "dart_analyzable_info_extending", "dart_analyzable_info_with_package", "dart_package_identity", "declare_hooks", "env_keys_info", "forward_origins", "native_defines_reset", "read_env", "register_hook_actions")
load("//flutter/private:flutter_info.bzl", "LINK_HOOK_ATTR", "flutter_info", "flutter_info_forward_aspect")
load("//flutter/private:flutter_kernel_tools.bzl", "check_library_module_compiler")

visibility(["//flutter/..."])

# Analysis-only: `package:sky_engine`'s `lib/_embedder.yaml` is the only way the
# analyzer resolves `dart:ui`. Reaches `flutter_analyzable_info` alone.
SKY_ENGINE_ATTR = attr.label(
    doc = "Analysis-only: supplies `lib/_embedder.yaml`, the only way the analyzer resolves `dart:ui`.",
    default = Label("@flutter_sky_engine//:sky_engine"),
    providers = [DartInfo],
)

def flutter_analyzable_info(ctx, package_name, lib_root, base_info = None):
    """The package a Flutter library rule declares, as the analyzer sees it.

    The same package its `DartInfo` records, with `package:sky_engine` added.
    Compilation gets `dart:ui` from the patched SDK; the analyzer resolves it
    only through `sky_engine`'s `lib/_embedder.yaml`, so without this every
    `dart:ui` import is unresolved. `DartInfo` is untouched, so no compile input
    changes, and the analyzer prefers this provider when a target has both.

    Args:
      ctx: The rule context. Reads `deps`, `srcs`, `resources`, `code_assets`,
        `language_version`, `version` and `_sky_engine` (`SKY_ENGINE_ATTR`).
      package_name: The Dart package name the rule's `DartInfo` uses.
      lib_root: The package root the rule's `DartInfo` uses.
      base_info: Optional already-constructed `DartInfo` for this rule; when
        supplied, `_sky_engine` is merged onto it without rebuilding the
        primary `deps` closure.

    Returns:
      A `DartAnalyzableInfo` whose package map adds `package:sky_engine` to the `DartInfo` one.
    """
    if base_info != None:
        return dart_analyzable_info_extending(
            base_info,
            extra_deps = [ctx.attr._sky_engine],
            package_srcs = ctx.files.srcs,
        )
    return dart_analyzable_info_with_package(
        label = ctx.label,
        package = dart_package_identity(
            package_name = package_name,
            lib_root = lib_root,
            language_version = ctx.attr.language_version,
            version = ctx.attr.version,
        ),
        deps = ctx.attr.deps + [ctx.attr._sky_engine],
        package_srcs = ctx.files.srcs,
        resources = ctx.files.resources,
        code_assets = ctx.attr.code_assets,
    )

def _record_owner(ctx):
    """The label that owns the target's package record: its own, or its `package_part`'s.

    With one owner the closure facts call the closure clean, and the readers
    of a clean closure skip the checks for a split package. `_check_part`
    makes up for them.

    Args:
      ctx: The rule context.

    Returns:
      A `Label`.
    """
    return ctx.label if ctx.attr.package_part == None else ctx.attr.package_part.label

def _check_part(ctx, info):
    """Fails unless the target and its `package_part` are one package with no file in both.

    Args:
      ctx: The rule context.
      info: The target's own `DartInfo`.
    """
    part = ctx.attr.package_part
    if part == None:
        return
    problem = None
    if (part.label.repo_name, part.label.package) != (ctx.label.repo_name, ctx.label.package):
        problem = "is in another Bazel package"
    elif part.label not in [dep.label for dep in ctx.attr.deps]:
        problem = "is not in `deps`"
    elif part[DartInfo].owned_packages != info.owned_packages:
        problem = "states another package record"
    else:
        own = {f.path: True for f in ctx.files.srcs + ctx.files.resources}

        # lint-allow: depset-flatten the part's own files, a few
        both = [f.short_path for f in part[DefaultInfo].files.to_list() if f.path in own]
        if both:
            problem = "lists `%s` too" % both[0]
    if problem != None:
        fail("%s: `package_part` %s %s." % (ctx.label, part.label, problem))

def _flutter_library_impl(ctx):
    """Rule implementation for `flutter_library`."""
    check_library_module_compiler(ctx)
    package_name = derive_package_name(
        ctx.attr.package_name,
        ctx.label.package,
        ctx.label.name,
    )
    lib_root = derive_lib_root(ctx.label.workspace_root, ctx.label.package)

    # `resources` names the non-Dart remainder of `lib/`; a Dart source there
    # is a mis-filed `srcs` entry, and identical paths with identical
    # extensions would otherwise collide silently. Mirrors `dart_library`.
    for f in ctx.files.resources:
        if f.extension == "dart":
            fail(
                ("%s: `%s` is a Dart source in `resources`. `resources` names " +
                 "the non-Dart remainder of `lib/`; Dart sources belong in " +
                 "`srcs`.") % (ctx.label, f.short_path),
            )

    # Both providers are built by their own constructor, and each merges its
    # dependencies' closures itself. This rule states only what a
    # `flutter_library` contributes.
    #
    # `data` is the package's own non-`lib/` files: its `pubspec.yaml`, its
    # licence and the files its pubspec names. An app's asset bundle reads
    # them from where they are, as `flutter build` reads a package's files
    # through the package config.
    #
    # Code assets go on the package record, which is what makes them propagate
    # the way pub does: depending on a package that owns one is enough.
    #
    # A package's build hook runs through rules_dart's hook runner, as for a
    # `dart_library`: its output directory goes on the package record.
    hooks = declare_hooks(ctx, ctx.files.srcs, ctx.files.resources)
    info = dart_info(
        label = _record_owner(ctx),
        package = dart_package_identity(
            package_name = package_name,
            lib_root = lib_root,
            language_version = ctx.attr.language_version,
            version = ctx.attr.version,
            package_files = ctx.files.data,
        ),
        deps = ctx.attr.deps,
        srcs = ctx.files.srcs,
        resources = ctx.files.resources,
        code_assets = ctx.attr.code_assets,
        link_hook = ctx.file.link_hook,
        hooks = hooks,
    )
    _check_part(ctx, info)
    register_hook_actions(ctx, hooks, info.owned_packages[0], [dep[DartInfo] for dep in ctx.attr.deps])
    return [
        DefaultInfo(
            files = depset(ctx.files.srcs + ctx.files.resources),
            runfiles = ctx.runfiles(files = ctx.files.srcs + ctx.files.resources + ctx.files.data),
        ),
        info,
        flutter_analyzable_info(ctx, package_name, lib_root, base_info = info),
        flutter_info(deps = ctx.attr.deps),
        coverage_common.instrumented_files_info(
            ctx,
            source_attributes = ["srcs"],
            dependency_attributes = ["deps"],
            extensions = ["dart"],
        ),
        forward_origins(
            ctx.attr.deps,
            [],
            ctx.files.srcs if ctx.coverage_instrumented() else [],
        ),
        env_keys_info(ctx, ctx.attr.deps),
    ]

# Without a build hook; a hook's actions are rules_dart's, tested there.
# rule_test_coverage: no-actions
flutter_library = rule(
    implementation = _flutter_library_impl,
    cfg = read_env,
    attrs = {
        "srcs": attr.label_list(
            doc = "Dart source files for this library.",
            allow_files = [".dart"],
            mandatory = True,
        ),
        "deps": attr.label_list(
            doc = "Other `dart_library` or `flutter_library` targets this library depends on.",
            providers = [DartInfo],
            aspects = [flutter_info_forward_aspect],
        ),
        "data": attr.label_list(
            doc = "The package's own files outside `lib/`: its `pubspec.yaml`, its licence, and " +
                  "the files its pubspec names (assets, fonts, shaders). The `flutter_library` macro " +
                  "adds the `pubspec.yaml` of its Bazel package; a rule used directly must list " +
                  "it, or the assets of packages reached only through this one are not bundled. " +
                  "An app that depends on " +
                  "the package bundles what the pubspec names from these, as `flutter build` " +
                  "does. Runtime-only: they reach no compile action.",
            allow_files = True,
        ),
        "resources": attr.label_list(
            doc = "Non-Dart files this package ships inside `lib/` — part of its published surface, but never compiled. Anything under `lib/` is addressable as `package:<name>/<path>` whatever its extension, so these are members of the package: they ride `DartInfo.transitive_resources` and are staged wherever the whole package is staged (the analyzer's project tree, `dart_test`/`dart_binary` runfiles), mirroring `dart_library`. `.dart` files belong in `srcs`.",
            allow_files = True,
        ),
        "package_part": attr.label(
            doc = "Experimental. A target of the same Bazel package that holds some libraries of this package. Only for generated packages: this target must be the only one that can reach it.",
            providers = [DartInfo],
        ),
        "package_name": attr.string(
            doc = "The Dart package name. If omitted, defaults to the last component of the Bazel package path.",
        ),
        "code_assets": attr.label_list(
            doc = "`dart_code_asset` targets: native libraries this package " +
                  "owns that Bazel builds (a `cc_shared_library`) rather than " +
                  "a build hook. Declared on the owning package rather than on " +
                  "the consuming application so they propagate the way a " +
                  "hook's do — depending on the package is enough.",
            providers = [DartCodeAssetInfo],
            cfg = native_defines_reset,
        ),
        "version": attr.string(
            doc = "The package's own version, as resolved by pub (e.g. `2.2.0`). " +
                  "Set automatically by the generated pub spokes; leave it empty on " +
                  "hand-written targets, which have no resolved version to state. " +
                  "Mirrors `dart_library`'s attribute, and has its one use: when a " +
                  "single package name arrives from two hubs, two records stating " +
                  "different versions fail the build instead of the first one " +
                  "silently standing in for the second. An empty version never " +
                  "conflicts.",
        ),
        "link_hook": LINK_HOOK_ATTR,
        "language_version": attr.string(
            doc = "Dart language version (`<major>.<minor>`) for this package's `package_config.json` entry. Mirrors `dart_library`'s attribute. Empty string means defer to the toolchain default.",
        ),
        "_sky_engine": SKY_ENGINE_ATTR,
    } | READ_ENV_ATTRS | BUILD_HOOK_ATTRS,
    # Optional: only to refuse a Flutter toolchain whose Dart SDK has no module compiler.
    toolchains = [
        config_common.toolchain_type("@rules_flutter//flutter:toolchain_type", mandatory = False),
    ] + MODULAR_KERNEL_TOOLCHAINS,
    fragments = BUILD_HOOK_FRAGMENTS,
    doc = "Collects Flutter sources and the package's own files, propagates DartInfo and FlutterInfo. Does not compile.",
)
