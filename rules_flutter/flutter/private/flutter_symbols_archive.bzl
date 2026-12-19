"""Packages Dart `.symbols` and `.obfuscation_map.json` files into a reproducible zip."""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//flutter:providers.bzl", "FlutterApplicationInfo", "FlutterBundleInfo")
load("//flutter/private:flutter_bundle.bzl", "APP_VERSION_FLAG_ATTRS")

visibility(["//flutter/..."])

def _format_label(ctx, label):
    if label.workspace_name == ctx.label.workspace_name and label.package == ctx.label.package:
        return ":" + label.name
    return str(label)

def _collect_symbol_files(dep):
    if OutputGroupInfo in dep:
        og = dep[OutputGroupInfo]
        if hasattr(og, "debug_info") or hasattr(og, "obfuscation_map"):
            files = []
            seen = {}
            for group_name in ("debug_info", "obfuscation_map"):
                if hasattr(og, group_name):
                    # lint-allow: depset-flatten terminal: bounded by symbol files of one release target
                    for f in getattr(og, group_name).to_list():
                        if f.path not in seen:
                            seen[f.path] = True
                            files.append(f)
            return files

    # lint-allow: depset-flatten terminal: bounded by symbol files of one release target
    return dep.files.to_list()

def _resolve_metadata(ctx):
    default_app = ""
    default_version = ""
    default_build_number = ""
    version_file = ctx.file.version_file

    if ctx.attr.application:
        app_target = ctx.attr.application
        if FlutterBundleInfo in app_target:
            bi = app_target[FlutterBundleInfo]
            if bi.app_name:
                default_app = bi.app_name
            elif bi.application and bi.application.package_name:
                default_app = bi.application.package_name
            if type(bi.build_name) == "string":
                default_version = bi.build_name
            elif version_file == None and type(bi.build_name) == "File":
                version_file = bi.build_name
            if type(bi.build_number) == "string":
                default_build_number = bi.build_number
            elif version_file == None and type(bi.build_number) == "File":
                version_file = bi.build_number
            if version_file == None and bi.application and bi.application.version_file:
                version_file = bi.application.version_file
        elif FlutterApplicationInfo in app_target:
            ai = app_target[FlutterApplicationInfo]
            default_app = ai.package_name
            if version_file == None:
                version_file = ai.version_file

    flag_version = ctx.attr._build_name_flag[BuildSettingInfo].value
    flag_build_number = ctx.attr._build_number_flag[BuildSettingInfo].value
    return struct(
        app = ctx.attr.app or default_app,
        version = flag_version or ctx.attr.version or default_version,
        build_number = flag_build_number or ctx.attr.build_number or default_build_number,
        version_file = version_file,
    )

def _flutter_symbols_archive_impl(ctx):
    input_specs = []
    input_files = []
    seen_input_paths = {}
    for dep in ctx.attr.symbols:
        dep_label = _format_label(ctx, dep.label)
        for f in _collect_symbol_files(dep):
            input_specs.append({
                "label": dep_label,
                "path": f.path,
                "basename": f.basename,
            })
            if f.path not in seen_input_paths:
                seen_input_paths[f.path] = True
                input_files.append(f)

    meta = _resolve_metadata(ctx)
    out_zip = ctx.actions.declare_file(ctx.label.name + ".zip")
    spec_file = ctx.actions.declare_file(ctx.label.name + ".symbols_archive_spec.json")
    ctx.actions.write(
        output = spec_file,
        content = json.encode({
            "target_label": str(ctx.label),
            "output": out_zip.path,
            "app": meta.app,
            "version": meta.version,
            "build_number": meta.build_number,
            "version_file": meta.version_file.path if meta.version_file else "",
            "inputs": input_specs,
        }),
    )

    action_inputs = input_files + [spec_file]
    if meta.version_file:
        action_inputs.append(meta.version_file)

    ctx.actions.run(
        executable = ctx.executable._tool,
        arguments = [spec_file.path],
        inputs = action_inputs,
        outputs = [out_zip],
        mnemonic = "FlutterSymbolsArchive",
        progress_message = "Archiving Dart symbols %{label}",
        toolchain = None,
    )

    return [DefaultInfo(files = depset([out_zip]))]

flutter_symbols_archive = rule(
    implementation = _flutter_symbols_archive_impl,
    attrs = {
        "symbols": attr.label_list(
            allow_files = True,
            mandatory = True,
            doc = (
                "Symbol targets (`<name>_symbols` of Android, iOS, macOS, Linux, or Windows " +
                "apps) or `.symbols` and `.obfuscation_map.json` files to archive."
            ),
        ),
        "app": attr.string(
            default = "",
            doc = (
                "Application name recorded once as `app` in `manifest.json`. Defaults to the " +
                "name from `application` when set, else `\"\"`."
            ),
        ),
        "version": attr.string(
            default = "",
            doc = (
                "Version string recorded once as `version` in `manifest.json`. Overrides " +
                "`version_file` and `application`; overridden by " +
                "`--@rules_flutter//flutter:build_name`."
            ),
        ),
        "build_number": attr.string(
            default = "",
            doc = (
                "Build number recorded once as `build_number` in `manifest.json`. Overrides " +
                "`version_file` and `application`; overridden by " +
                "`--@rules_flutter//flutter:build_number`."
            ),
        ),
        "version_file": attr.label(
            allow_single_file = [".json"],
            doc = (
                "Optional JSON file (`{\"build_name\": ..., \"build_number\": ...}`, such as a " +
                "`flutter_application` target's `version` output group) supplying `version` and " +
                "`build_number` when not set by attributes or flags."
            ),
        ),
        "application": attr.label(
            providers = [[FlutterApplicationInfo], [FlutterBundleInfo]],
            doc = (
                "Optional `flutter_application` or platform bundle target providing default " +
                "`app`, `version`, and `build_number` metadata (including `version_file`)."
            ),
        ),
        "_tool": attr.label(
            default = Label("//flutter/private/tools:symbols_archive"),
            executable = True,
            cfg = "exec",
            doc = "Host tool that reads ELF/Mach-O build IDs and writes the deterministic zip.",
        ),
    } | APP_VERSION_FLAG_ATTRS,
    doc = (
        "Packages `.symbols` files and `.obfuscation_map.json` maps of one release into a " +
        "reproducible `<name>.zip` containing `<os>-<arch>/app.<os>-<arch>.symbols`, " +
        "`<os>-<arch>/obfuscation_map.json`, and `manifest.json` (with `app`, `version`, " +
        "`build_number`, and each file's `os`, `arch`, `build_id`, and `sha256`).\n\n" +
        "Build IDs are read directly from ELF `.note.gnu.build-id` or Mach-O `LC_UUID` headers " +
        "on any host. Passing two different files for the same `<os>-<arch>` fails naming " +
        "both targets; byte-identical duplicates are deduplicated."
    ),
)
