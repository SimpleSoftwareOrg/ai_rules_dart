# Internal to rules_flutter. No promise; may change in any release.

"""Shared Starlark helpers for collecting IDE package metadata and generated Dart sources.

Used by `@rules_dart//dart:ide.bzl%dart_ide_files` and extended by
`@rules_flutter//flutter:ide.bzl%flutter_ide_files`.
"""

load("//dart:providers.bzl", "DartAnalyzableInfo", "DartInfo")
load("//dart/private:common.bzl", "owned_package_records", "stable_path")

IDE_PACKAGES_GROUP = "dart_ide_packages"
IDE_GENERATED_GROUP = "dart_ide_generated"

def target_dart_info(target):
    """Returns the `DartInfo` carried by `target`, or `None`.

    Args:
      target: The inspected Bazel `Target`.

    Returns:
      The `DartInfo` provider carried by `target`, or `None`.
    """
    if DartInfo in target:
        return target[DartInfo]
    if DartAnalyzableInfo in target:
        return target[DartAnalyzableInfo].dart_info
    return None

def _package_record_dict(record):
    """Encodes a `DartPackageInfo` record into a JSON-serializable dict."""
    return {
        "languageVersion": getattr(record, "language_version", ""),
        "name": record.package_name,
        "root": stable_path(record.lib_root),
        "version": getattr(record, "version", ""),
    }

def _package_line(record):
    """Encodes a `DartPackageInfo` as a JSON line for `args.add_all`, or `None`."""
    if not record.package_name:
        return None
    return json.encode(_package_record_dict(record))

def generated_dart_srcs(ctx):
    """Returns non-source `.dart` `File`s listed in `srcs` or `main`.

    Args:
      ctx: The aspect rule context.

    Returns:
      A list of generated `.dart` `File` objects.
    """
    files = list(getattr(ctx.rule.files, "srcs", None) or [])
    main = getattr(ctx.rule.file, "main", None)
    if main != None and main not in files:
        files.append(main)
    return [
        f
        for f in files
        if not f.is_source and f.extension == "dart" and not f.is_directory
    ]

def _owning_package_record(short_path, records):
    """Returns the `DartPackageInfo` whose `lib_root` best contains `short_path`."""
    best = None
    best_len = -1
    for record in records:
        root = record.lib_root
        if not root:
            continue
        if (short_path == root or short_path.startswith(root + "/")) and len(root) > best_len:
            best = record
            best_len = len(root)
    return best

def _generated_manifest(own_generated, records, app_package, workspace_root, label_package):
    """Builds the `.dart_ide_generated.json` manifest dict for `own_generated`."""
    sources = {}
    packages = {}
    app_root = None
    if app_package and workspace_root:
        app_root = (workspace_root + "/" + label_package) if label_package else workspace_root
        if app_root.endswith("/lib"):
            app_root = app_root[:-4]

    for f in own_generated:
        path = stable_path(f.short_path)
        sources[path] = str(f.owner)
        if not f.short_path.startswith("../"):
            continue
        record = _owning_package_record(f.short_path, records)
        if record != None:
            packages[path] = {
                "name": record.package_name,
                "root": stable_path(record.lib_root),
            }
        elif app_root and (path == app_root or path.startswith(app_root + "/")):
            packages[path] = {
                "name": app_package,
                "root": app_root,
            }

    manifest = {"sources": sources}
    if packages:
        manifest["packages"] = packages
    return manifest

def collect_ide_outputs(
        target,
        ctx,
        extra_deps = [],
        extra_generated = [],
        include_deps_packages = False):
    """Collects `packages` and `generated` depsets for `target` without compiling.

    Args:
      target: The inspected Bazel `Target` visited by the aspect.
      ctx: The aspect rule context for `target`.
      extra_deps: Additional `Target`s providing `DartInfo` (such as
        `sky_engine`) whose transitive packages join `packages` when
        `target` is visited in the main repository.
      extra_generated: Additional non-source `.dart` `File`s to track.
      include_deps_packages: When True and `target` carries neither `DartInfo`
        nor `DartAnalyzableInfo`, collect transitive packages from `ctx.rule.attr.deps`
        (and `extra_deps`) anyway (used for `flutter_application`).

    Returns:
      Struct with `packages` and `generated` `list[depset[File]]`.
    """
    packages = []
    generated = []

    dart_info = target_dart_info(target)
    transitive_package_sets = []
    owned = []
    records = []
    if dart_info != None:
        transitive_package_sets.append(dart_info.transitive_packages)
        records = [r for r in owned_package_records(dart_info) if r.package_name]
        owned = [_package_record_dict(r) for r in records]
    elif include_deps_packages:
        for dep in getattr(ctx.rule.attr, "deps", None) or []:
            if type(dep) == "Target" and DartInfo in dep:
                transitive_package_sets.append(dep[DartInfo].transitive_packages)

    if transitive_package_sets:
        for extra in extra_deps:
            if type(extra) == "Target" and DartInfo in extra:
                transitive_package_sets.append(extra[DartInfo].transitive_packages)

    if transitive_package_sets and not ctx.label.workspace_root:
        packages_file = ctx.actions.declare_file(ctx.label.name + ".dart_ide_packages.jsonl")
        args = ctx.actions.args()
        args.set_param_file_format("multiline")
        args.add_all(
            depset(transitive = transitive_package_sets),
            map_each = _package_line,
            uniquify = True,
        )
        ctx.actions.write(output = packages_file, content = args)

        target_info = ctx.actions.declare_file(ctx.label.name + ".dart_ide_target.json")
        ctx.actions.write(
            output = target_info,
            content = json.encode({
                "bazelPackage": ctx.label.package,
                "kind": ctx.rule.kind,
                "label": str(ctx.label),
                "owned": owned,
                "packagesFile": packages_file.path,
            }),
        )
        packages.append(depset([target_info, packages_file]))

    if dart_info != None or include_deps_packages:
        own_generated = generated_dart_srcs(ctx)
        for f in extra_generated:
            if f not in own_generated:
                own_generated.append(f)
        if own_generated:
            manifest_file = ctx.actions.declare_file(ctx.label.name + ".dart_ide_generated.json")
            ctx.actions.write(
                output = manifest_file,
                content = json.encode(_generated_manifest(
                    own_generated,
                    records = records,
                    app_package = getattr(ctx.rule.attr, "package_name", None),
                    workspace_root = ctx.label.workspace_root,
                    label_package = ctx.label.package,
                )),
            )
            generated.append(depset(own_generated + [manifest_file]))

    return struct(packages = packages, generated = generated)

def forward_ide_outputs(ctx, packages, generated, attr_names = ("deps", "members")):
    """Appends transitive IDE output groups from `attr_names` and returns `OutputGroupInfo`.

    Args:
      ctx: The aspect rule context.
      packages: Mutable list of package output-group depsets.
      generated: Mutable list of generated-file output-group depsets.
      attr_names: Rule attributes to walk for transitive IDE outputs.

    Returns:
      A single-element list containing the merged `OutputGroupInfo`.
    """
    for attr_name in attr_names:
        attr = getattr(ctx.rule.attr, attr_name, None)
        if attr == None:
            continue
        deps = attr if type(attr) == "list" else [attr]
        for dep in deps:
            if type(dep) == "Target" and OutputGroupInfo in dep:
                groups = dep[OutputGroupInfo]
                pkg_group = getattr(groups, IDE_PACKAGES_GROUP, None)
                if pkg_group != None:
                    packages.append(pkg_group)
                gen_group = getattr(groups, IDE_GENERATED_GROUP, None)
                if gen_group != None:
                    generated.append(gen_group)

    return [OutputGroupInfo(
        dart_ide_packages = depset(transitive = packages),
        dart_ide_generated = depset(transitive = generated),
    )]
