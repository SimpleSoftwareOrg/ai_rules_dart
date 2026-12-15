"""Reusable rules for updating and checking workspace files from Bazel outputs."""

load("//dart/private:common.bzl", "WINDOWS_CONSTRAINT_ATTR", "runfiles_path")

visibility(["//dart/..."])

def _pkg_prefix(label):
    return label.package + "/" if label.package else ""

def _pkg_short_prefix(label):
    ws_prefix = ("../" + label.workspace_name + "/") if label.workspace_root else ""
    return ws_prefix + _pkg_prefix(label)

def _single_generated_file(ctx, target):
    # lint-allow: depset-flatten single-file output key from label_keyed_string_dict; asserted length 1
    files = target.files.to_list()
    if len(files) != 1:
        fail("%s: file target %s must produce exactly one file, got %d." % (ctx.label, target.label, len(files)))
    return files[0]

def _validate_rel_path(ctx, path, attr_name, allow_empty = False):
    if not path:
        if allow_empty:
            return ""
        fail("%s: %s path must not be empty." % (ctx.label, attr_name))
    if path.startswith("/") or "\\" in path or ":" in path:
        fail("%s: %s path %r must be a relative POSIX path without '\\' or ':'." % (ctx.label, attr_name, path))
    parts = [seg for seg in path.split("/") if seg and seg != "."]
    for seg in parts:
        if seg == "..":
            fail("%s: %s path %r must not contain '..' segments." % (ctx.label, attr_name, path))
    normalized = "/".join(parts)
    if not normalized and not allow_empty:
        fail("%s: %s path %r must name a file or directory." % (ctx.label, attr_name, path))
    return normalized

def _symlink_tool(ctx):
    is_windows = ctx.target_platform_has_constraint(
        ctx.attr._windows_constraint[platform_common.ConstraintValueInfo],
    )
    executable = ctx.actions.declare_file(
        ctx.label.name + (".exe" if is_windows else ""),
    )
    ctx.actions.symlink(
        output = executable,
        target_file = ctx.executable._tool,
        is_executable = True,
    )
    return executable

def _source_files_update_impl(ctx):
    pkg_prefix = _pkg_prefix(ctx.label)
    entries = []
    gen_files = []
    for target, raw_dest_rel in ctx.attr.files.items():
        dest_rel = _validate_rel_path(ctx, raw_dest_rel, "files")
        gen_file = _single_generated_file(ctx, target)
        gen_files.append(gen_file)
        entries.append({
            "generated": runfiles_path(gen_file, ctx.workspace_name),
            "workspace_path": pkg_prefix + dest_rel,
        })

    clean_scan_dir = _validate_rel_path(ctx, ctx.attr.scan_dir, "scan_dir", allow_empty = True)
    scan_dir = pkg_prefix + clean_scan_dir if clean_scan_dir else ctx.label.package
    stale_candidates = [
        pkg_prefix + _validate_rel_path(ctx, path, "stale_candidates")
        for path in ctx.attr.stale_candidates
    ]
    update_command = ctx.attr.update_command or (
        "bazel run %s:%s" % ("//" + ctx.label.package if ctx.label.package else "//", ctx.label.name)
    )

    config_file = ctx.actions.declare_file(ctx.label.name + ".source_files_update.json")
    ctx.actions.write(
        output = config_file,
        content = json.encode({
            "entries": entries,
            "mode": "update",
            "scan_dir": scan_dir,
            "stale_candidates": stale_candidates,
            "stale_suffixes": ctx.attr.stale_suffixes,
            "update_command": update_command,
        }),
    )

    executable = _symlink_tool(ctx)
    runfiles = ctx.runfiles(files = gen_files + [config_file])
    runfiles = runfiles.merge(ctx.attr._tool[DefaultInfo].default_runfiles)
    config_key = runfiles_path(config_file, ctx.workspace_name)

    return [
        DefaultInfo(executable = executable, runfiles = runfiles),
        RunEnvironmentInfo(environment = {"RULES_DART_SOURCE_FILES_CONFIG": config_key}),
        OutputGroupInfo(source_files_config = depset([config_file])),
    ]

source_files_update = rule(
    implementation = _source_files_update_impl,
    attrs = dict({
        "files": attr.label_keyed_string_dict(
            doc = "Mapping from each single-file generated output target to its package-relative destination path in the workspace.",
            mandatory = True,
            allow_files = True,
        ),
        "update_command": attr.string(
            doc = "User-facing `bazel run` command printed in diagnostics. Defaults to `bazel run //<pkg>:<name>`.",
        ),
        "scan_dir": attr.string(
            doc = "Package-relative directory scanned during update for stale generated-looking files matching `stale_suffixes`.",
        ),
        "stale_suffixes": attr.string_list(
            doc = "Filename suffixes used when scanning `scan_dir` for stale generated files not present in `files`.",
        ),
        "stale_candidates": attr.string_list(
            doc = "Package-relative workspace paths reported as stale without deletion when present on disk and absent from `files`.",
        ),
        "_tool": attr.label(
            doc = "Dart executable implementing workspace updates and staleness checks. Defaults to `//dart/private/tools:source_files_tool`.",
            default = "//dart/private/tools:source_files_tool",
            executable = True,
            cfg = "target",
        ),
    }, **WINDOWS_CONSTRAINT_ATTR),
    executable = True,
    doc = "Copies generated Bazel outputs into `BUILD_WORKSPACE_DIRECTORY` under `bazel run` and reports stale generated files without deleting them.",
)

def _source_files_check_test_impl(ctx):
    pkg_prefix = _pkg_prefix(ctx.label)
    pkg_short_prefix = _pkg_short_prefix(ctx.label)

    committed_by_rel = {}
    for f in ctx.files.committed:
        if not f.short_path.startswith(pkg_short_prefix):
            fail("%s: committed file %s is outside package %s." % (ctx.label, f.short_path, ctx.label.package or "//"))
        committed_by_rel[f.short_path[len(pkg_short_prefix):]] = f

    missing = [_validate_rel_path(ctx, m, "missing") for m in ctx.attr.missing]
    missing_set = {m: True for m in missing}
    entries = []
    gen_files = []
    covered_dests = {}
    for target, raw_dest_rel in ctx.attr.files.items():
        dest_rel = _validate_rel_path(ctx, raw_dest_rel, "files")
        gen_file = _single_generated_file(ctx, target)
        gen_files.append(gen_file)
        covered_dests[dest_rel] = True
        committed_file = None if dest_rel in missing_set else committed_by_rel.get(dest_rel)
        entries.append({
            "committed": runfiles_path(committed_file, ctx.workspace_name) if committed_file != None else None,
            "generated": runfiles_path(gen_file, ctx.workspace_name),
            "workspace_path": pkg_prefix + dest_rel,
        })

    for dest_rel in missing:
        if dest_rel not in covered_dests:
            entries.append({
                "committed": None,
                "generated": None,
                "workspace_path": pkg_prefix + dest_rel,
            })

    stale_candidates = [
        pkg_prefix + _validate_rel_path(ctx, path, "stale_candidates")
        for path in ctx.attr.stale_candidates
    ]
    config_file = ctx.actions.declare_file(ctx.label.name + ".source_files_check.json")
    ctx.actions.write(
        output = config_file,
        content = json.encode({
            "entries": entries,
            "mode": "check",
            "stale_candidates": stale_candidates,
            "update_command": ctx.attr.update_command,
        }),
    )

    executable = _symlink_tool(ctx)
    runfiles = ctx.runfiles(files = gen_files + ctx.files.committed + [config_file])
    runfiles = runfiles.merge(ctx.attr._tool[DefaultInfo].default_runfiles)
    config_key = runfiles_path(config_file, ctx.workspace_name)

    return [
        DefaultInfo(executable = executable, runfiles = runfiles),
        RunEnvironmentInfo(environment = {"RULES_DART_SOURCE_FILES_CONFIG": config_key}),
        OutputGroupInfo(source_files_config = depset([config_file])),
    ]

source_files_check_test = rule(
    implementation = _source_files_check_test_impl,
    attrs = dict({
        "files": attr.label_keyed_string_dict(
            doc = "Mapping from each single-file generated output target to its package-relative checked-in path in the workspace.",
            mandatory = True,
            allow_files = True,
        ),
        "committed": attr.label_list(
            doc = "Existing checked-in source files found at load time (typically via `native.glob(..., allow_empty = True)`).",
            allow_files = True,
        ),
        "missing": attr.string_list(
            doc = "Package-relative paths missing from the workspace at load time so the check fails with their names instead of breaking analysis.",
        ),
        "update_command": attr.string(
            doc = "Exact `bazel run` command printed when checked-in files are missing or out of date.",
            mandatory = True,
        ),
        "stale_candidates": attr.string_list(
            doc = "Package-relative workspace paths reported as stale without deletion when absent from `files`.",
        ),
        "_tool": attr.label(
            doc = "Dart executable comparing checked-in files against generated outputs. Defaults to `//dart/private/tools:source_files_tool`.",
            default = "//dart/private/tools:source_files_tool",
            executable = True,
            cfg = "target",
        ),
    }, **WINDOWS_CONSTRAINT_ATTR),
    test = True,
    doc = "Checks under `bazel test` that checked-in workspace files exist and match Bazel-generated outputs byte for byte.",
)
