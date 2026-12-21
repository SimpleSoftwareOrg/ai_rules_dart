"""A staged project described by a manifest and laid out at execution.

The `dart_analyze` aspect's actions read a project tree: the target's files,
what they resolve against, the options files, a package config and pubspec
stubs (see `project_staging.bzl` for the layout and why it has that shape).
Staging that tree at analysis time cost one declared file and one symlink
action per file of the closure, for every analyzed target, and a Starlark pass
over the flattened closure for the generated files.

Here the aspect writes one manifest per project instead. It is an `Args`
written to a file, so Bazel expands the closure's depsets into it at execution
and nothing is flattened in Starlark. The action that reads the project takes
the same depsets as inputs, a declared directory to lay the project out in,
and `--layout <manifest> --project <dir>/<name>.proj`; the runner builds the
tree there from the manifest before it reads anything
(`//dart/private/tools:project_layout.dart`), and removes it afterwards.
"""

visibility(["//dart/..."])

def _pkg_record(pkg):
    return "pkg\t%s\t%s\t%s\t%s\t%s" % (
        pkg.package_name,
        pkg.lib_root,
        getattr(pkg, "language_version", "") or "",
        getattr(pkg, "workspace_root", "") or "",
        getattr(pkg, "version", "") or "",
    )

def _layout_path(f):
    # A generated file by its path below its configuration's output root, so
    # the manifest is the same in every configuration (`-c` mode, test
    # transition): a FileWrite's content is not path-mapped. The action that
    # reads the manifest passes the paths themselves, `--layout-gen`, in the
    # same order (`add_layout_args`).
    return f.path if f.is_source else "=" + f.path[len(f.root.path) + 1:]

def _gen_path(f):
    return None if f.is_source else f.path

def _file_record(f):
    return "file\t%s\t%s\t%s\t%s" % (
        _layout_path(f),
        f.short_path,
        f.owner.workspace_root if f.owner != None else "",
        "1" if f.is_directory else "0",
    )

def _raw_file_record(f):
    return "file\t%s\t%s\t%s\t%s" % (
        f.path,
        f.short_path,
        f.owner.workspace_root if f.owner != None else "",
        "1" if f.is_directory else "0",
    )

def _staged_file_record(entry):
    f = entry.file
    return "file\t%s\t%s\t%s\t%s" % (
        _layout_path(f),
        entry.short_path,
        f.owner.workspace_root if f.owner != None else "",
        "1" if f.is_directory else "0",
    )

def _raw_staged_file_record(entry):
    f = entry.file
    return "file\t%s\t%s\t%s\t%s" % (
        f.path,
        entry.short_path,
        f.owner.workspace_root if f.owner != None else "",
        "1" if f.is_directory else "0",
    )

def _own_record(f):
    return "own\t%s\t%s" % (_layout_path(f), f.short_path)

def _raw_own_record(f):
    return "own\t%s\t%s" % (f.path, f.short_path)

def _staged_options_record(entry):
    return "options\t%s\t%s" % (_layout_path(entry.file), entry.short_path)

def _raw_staged_options_record(entry):
    return "options\t%s\t%s" % (entry.file.path, entry.short_path)

def ancestor_dirs(paths):
    """Returns the set of directory paths at or above any `short_path` in `paths`.

    Args:
      paths: Iterable of workspace-relative `short_path` strings.

    Returns:
      A dict mapping each directory `short_path` at or above any entry in
      `paths` (including `""` for the workspace root when `paths` is non-empty)
      to `True`.
    """
    own_dirs = {p.rpartition("/")[0]: True for p in paths}
    ancestors = {}
    for d in own_dirs:
        if d:
            parts = d.split("/")
            for i in range(len(parts), 0, -1):
                parent = "/".join(parts[:i])
                if parent in ancestors:
                    break
                ancestors[parent] = True
        ancestors[""] = True
    return ancestors

def governing_options_files(config, own):
    """Returns the `File`s in `config.options_files` at or above any `File` in `own`.

    Args:
      config: The `DartAnalysisConfigInfo` provider.
      own: List of the target's checked `File`s.

    Returns:
      List of `File`s in `config.options_files` whose directory is at or above
      one of `own`, in `config`'s order.
    """
    if not own:
        return []
    ancestors = ancestor_dirs([f.short_path for f in own])
    return [
        f
        for f in config.options_files
        if f.short_path.rpartition("/")[0] in ancestors
    ]

def _governing_options_entries(config, own, format_options):
    if not own:
        return []
    ancestors = ancestor_dirs([f.short_path for f in own])
    format_files = getattr(config, "format_options_files", None) if format_options else None
    entries = []
    for i, orig in enumerate(config.options_files):
        if orig.short_path.rpartition("/")[0] not in ancestors:
            continue
        entries.append(struct(
            file = format_files[i] if format_files != None else orig,
            short_path = orig.short_path,
        ))
    return entries

def project_layout(ctx, config, packages, files, own, name, sdk_version, all_packages_named, format_options = False, relative_gen = True, closure_packages = None):
    """Writes the manifest of a project holding the governing options files `config` lists.

    The counterpart of `stage_dart_project(..., copy_external = False)`:
    the same tree, laid out by the runner at execution.

    Args:
      ctx: The aspect context.
      config: The `DartAnalysisConfigInfo` to stage.
      packages: List of depsets or lists of `DartPackageInfo`, in order; the
        config's own packages follow them. The first record of a name wins;
        two that state different versions fail the action.
      files: List of depsets or lists of Files to stage, in order; the
        config's files and options files follow them.
      own: List of the Files being checked.
      name: Prefix of the project's `<name>.proj` and `<name>.extpkgs`.
      sdk_version: The toolchain SDK's version, the staged SDK constraint of a
        package that states no `language_version`.
      all_packages_named: Name every external package in the config, not
        only those with files staged.
      format_options: When True and `config.format_options_files` is set, stage
        each governing options file's formatter stand-in at the original
        workspace `short_path`.
      relative_gen: Whether generated files are written as `=<root-relative>`
        and passed via `--layout-gen` so `.layout` stays config-independent.
      closure_packages: A depset of `DartPackageInfo` of the closure, written
        to a manifest of its own (`closure_manifest`) that the runner reads
        before the main one. The analysis of a target names that file unused
        when the libraries it read decided its result, so a package the
        closure gains or loses does not change its main manifest. None keeps
        every record in the main manifest.

    Returns:
      `struct(name, manifest, closure_manifest, inputs, groups)`: `inputs` is
      a depset of the manifests and every file it stages.
    """
    args = ctx.actions.args()
    args.set_param_file_format("multiline")
    args.add("name\t" + name)
    args.add("sdk\t" + sdk_version)
    args.add("named\t" + ("1" if all_packages_named else "0"))

    # The runner refuses two records of one package that disagree, as
    # `merge_package_records` did, and names where each came from.
    closure_manifest = None
    if closure_packages != None:
        closure = ctx.actions.args()
        closure.set_param_file_format("multiline")
        closure.add("origin\tthe dependencies of %s" % ctx.label)
        closure.add_all(closure_packages, map_each = _pkg_record)
        closure_manifest = ctx.actions.declare_file(name + ".closure.layout")
        ctx.actions.write(output = closure_manifest, content = closure)
    args.add("origin\tthe dependencies of %s" % ctx.label)
    for pkgs in packages:
        args.add_all(pkgs, map_each = _pkg_record)
    args.add("origin\tthe analysis config %s" % ctx.attr._config.label)
    args.add_all(config.packages, map_each = _pkg_record)
    options_entries = _governing_options_entries(config, own, format_options)
    staged = files + [config.files]
    file_rec = _file_record if relative_gen else _raw_file_record
    staged_file_rec = _staged_file_record if relative_gen else _raw_staged_file_record
    own_rec = _own_record if relative_gen else _raw_own_record
    options_rec = _staged_options_record if relative_gen else _raw_staged_options_record
    for group in staged:
        args.add_all(group, map_each = file_rec, expand_directories = False)
    args.add_all(options_entries, map_each = staged_file_rec)
    args.add_all(own, map_each = own_rec, expand_directories = False)
    args.add_all(options_entries, map_each = options_rec)

    manifest = ctx.actions.declare_file(name + ".layout")
    ctx.actions.write(output = manifest, content = args)

    options_files = [e.file for e in options_entries]
    direct = [manifest] + ([closure_manifest] if closure_manifest else []) + options_files
    transitive = []
    for group in staged:
        if type(group) == "depset":
            transitive.append(group)
        else:
            direct.extend(group)
    return struct(
        name = name,
        manifest = manifest,
        closure_manifest = closure_manifest,
        inputs = depset(direct = direct, transitive = transitive),
        # The groups in the manifest's order, for `--layout-gen`.
        groups = (staged + [options_files, own, options_files]) if relative_gen else [],
    )

def layout_directory(ctx, layout, action_name):
    """Declares the directory one action lays `layout` out in.

    Each action that reads a project lays out its own copy: two actions cannot
    share an output.

    Args:
      ctx: The aspect context.
      layout: A `project_layout` struct.
      action_name: Distinguishes this action's directory from the others'.

    Returns:
      `struct(dir, proj_path, proj_name, inputs, manifest, closure_manifest,
      groups)`: the declared directory, the project path to pass as
      `--project` and its basename, and the layout's inputs, manifests, and
      `--layout-gen` groups.
    """
    d = ctx.actions.declare_directory("%s.%s.stage" % (layout.name, action_name))
    return struct(
        dir = d,
        proj_path = "%s/%s.proj" % (d.path, layout.name),
        proj_name = layout.name + ".proj",
        inputs = layout.inputs,
        manifest = layout.manifest,
        closure_manifest = getattr(layout, "closure_manifest", None),
        groups = getattr(layout, "groups", ()),
    )

def add_layout_args(args, staged):
    """Adds `--layout`, `--layout-closure`, `--layout-gen` and `--project` for a `layout_directory` to `args`.

    Args:
      args: The `Args` of the action that reads the staged project.
      staged: The struct `layout_directory` returned: its `manifest` File,
        `closure_manifest` File or None, `dir` File, `proj_name` and `groups`.
    """
    args.add("--layout", staged.manifest)
    if getattr(staged, "closure_manifest", None) != None:
        args.add("--layout-closure", staged.closure_manifest)

    # The generated files' paths, in the manifest's order: mapped by path
    # mapping, unlike the manifest's content (see `_layout_path`).
    for group in staged.groups:
        args.add_all(group, map_each = _gen_path, before_each = "--layout-gen", expand_directories = False)

    # The directory as a `File`, not `proj_path`: path mapping maps a `File` only.
    args.add_all([staged.dir], before_each = "--project", format_each = "%s/" + staged.proj_name.replace("%", "%%"), expand_directories = False)
