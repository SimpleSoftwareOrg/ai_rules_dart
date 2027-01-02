"""Helpers for `flutter_dev_files` (`//flutter:dev_files.bzl`)."""

visibility(["//flutter/..."])

def app_scheme_root(lib_root):
    """Converts a `short_path`-style package root to an `org-dartlang-app:///` path.

    Args:
      lib_root: Package root path, with `../<repo>` for external repositories.

    Returns:
      The path with a leading `../` replaced by `external/`.
    """
    return "external/" + lib_root[len("../"):] if lib_root.startswith("../") else lib_root

def generated_dart_srcs(srcs, main = None):
    """Collects generated Dart files from `srcs` and an optional `main` file.

    Args:
      srcs: Sequence of `File` objects from the rule's `srcs` attribute, or `None`.
      main: Optional entry `File` when the target is an application or web bundle.

    Returns:
      List of non-source `.dart` `File` objects across main and external repositories.
    """
    files = list(srcs or [])
    if main and main not in files:
        files.append(main)
    return [
        f
        for f in files
        if not f.is_source and f.extension == "dart"
    ]

def owning_package_record(short_path, records):
    """Finds the package record whose `lib_root` contains `short_path`.

    Args:
      short_path: `File.short_path` of a generated source.
      records: Sequence of package records carrying `package_name` and `lib_root`.

    Returns:
      The matching record with the longest `lib_root`, or `None` if none matches.
    """
    best = None
    best_len = -1
    for r in records:
        root = r.lib_root
        if not root:
            continue
        if (short_path == root or short_path.startswith(root + "/")) and len(root) > best_len:
            best = r
            best_len = len(root)
    return best

def generated_manifest(
        own_generated,
        records = (),
        app_package = None,
        workspace_root = "",
        label_package = ""):
    """Builds the JSON dict for `.flutter_stock_dev_generated.json`.

    Args:
      own_generated: List of generated Dart `File` objects owned by the target.
      records: Sequence of `DartPackageInfo` records owned by the target.
      app_package: Application `package_name` when the target has no `DartInfo`.
      workspace_root: `ctx.label.workspace_root` of the target.
      label_package: `ctx.label.package` of the target.

    Returns:
      A dict with `"sources"` and, when external generated sources are present,
      an additive `"packages"` map of path to `{"name", "root"}`.
    """
    sources = {}
    packages = {}
    app_root = None
    if app_package and workspace_root:
        app_root = (workspace_root + "/" + label_package) if label_package else workspace_root
        if app_root.endswith("/lib"):
            app_root = app_root[:-4]

    for f in own_generated:
        path = app_scheme_root(f.short_path)
        sources[path] = str(f.owner)
        if not f.short_path.startswith("../"):
            continue
        record = owning_package_record(f.short_path, records)
        if record != None:
            packages[path] = {
                "name": record.package_name,
                "root": app_scheme_root(record.lib_root),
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

def reload_compiler_record(toolchain):
    """The reload compiler of a Flutter toolchain, as `flutter_dev` reads it.

    Args:
      toolchain: The `ToolchainInfo` of the Flutter toolchain, or None.

    Returns:
      struct: `compiler` (File or None) and `record` (dict): the JSON's fields, `compiler` (path or
      None) and `dartVersion` (the version of the SDK that runs it, or None).
    """
    sdk = getattr(toolchain, "flutter_sdk_info", None)
    compiler = getattr(toolchain, "dart_reload_compiler", None)
    return struct(
        compiler = compiler,
        record = {
            "compiler": compiler.path if compiler else None,
            "dartVersion": getattr(sdk, "dart_sdk_version", None),
        },
    )
