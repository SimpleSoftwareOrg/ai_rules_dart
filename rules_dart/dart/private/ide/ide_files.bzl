"""Aspect collecting package roots and generated Dart files for IDE setup.

Applied by `@rules_dart//dart:ide` (`bazel run @rules_dart//dart:ide`):

    bazel build //... \\
      --aspects=@rules_dart//dart:ide.bzl%dart_ide_files \\
      --output_groups=dart_ide_packages,dart_ide_generated

Only those two output groups are requested, so no library module, kernel,
executable, or test runner action runs. Only targets providing `DartInfo` or
`DartAnalyzableInfo` contribute package metadata and generated Dart sources.
"""

load("//dart:providers.bzl", "DartAnalyzableInfo", "DartInfo")
load("//dart/private:common.bzl", "owned_package_records", "stable_path")

visibility(["//dart/..."])

IDE_PACKAGES_GROUP = "dart_ide_packages"
IDE_GENERATED_GROUP = "dart_ide_generated"

def _target_dart_info(target):
    """Returns the `DartInfo` carried by `target`, or `None`."""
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

def _generated_dart_srcs(ctx):
    """Returns non-source `.dart` `File`s listed in `srcs` or `main`."""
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

def _dart_ide_files_aspect_impl(target, ctx):
    packages = []
    generated = []

    dart_info = _target_dart_info(target)
    if dart_info != None and not ctx.label.workspace_root:
        packages_file = ctx.actions.declare_file(ctx.label.name + ".dart_ide_packages.jsonl")
        args = ctx.actions.args()
        args.set_param_file_format("multiline")
        args.add_all(dart_info.transitive_packages, map_each = _package_line, uniquify = True)
        ctx.actions.write(output = packages_file, content = args)

        owned = [
            _package_record_dict(r)
            for r in owned_package_records(dart_info)
            if r.package_name
        ]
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

    if dart_info != None:
        own_generated = _generated_dart_srcs(ctx)
        if own_generated:
            records = [r for r in owned_package_records(dart_info) if r.package_name]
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

    for attr_name in ("deps", "members"):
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

dart_ide_files = aspect(
    implementation = _dart_ide_files_aspect_impl,
    attr_aspects = ["deps", "members"],
    doc = """Collects Dart package roots and generated Dart files for IDE configuration.

Applied by `@rules_dart//dart:ide` (`bazel run @rules_dart//dart:ide`), and
public so downstream rule sets (such as `rules_flutter`) can invoke or extend
it:

    bazel build //... \\
      --aspects=@rules_dart//dart:ide.bzl%dart_ide_files \\
      --output_groups=dart_ide_packages,dart_ide_generated

Output groups:
- `dart_ide_packages`: Target metadata and JSON-lines package root records
  (`name`, `root`, `languageVersion`, `version`) for every visited target's
  dependency closure, written without compiling any kernel or executable.
- `dart_ide_generated`: Generated `.dart` files listed in `srcs` or `main`
  together with `.dart_ide_generated.json` manifests mapping each path to its
  generator label.
""",
)
