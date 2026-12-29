"""Executable rule `flutter_symbols_upload` for uploading iOS dSYMs and Dart symbols."""

load("@rules_dart//dart:utils.bzl", "runfiles_path")
load("//flutter/private:apple_symbols.bzl", "AppleSymbolsInfo", "dedup_apple_symbols", "symbols_aspect")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR", "BuildModeInfo")
load("//flutter/private:debug_guard.bzl", "device_debug_refusal", "ship_refusal")
load("//flutter/private:flutter_bundle_info.bzl", "apple_flutter_bundle_aspect", "flutter_app_mode")

visibility(["//flutter/..."])

def _dedup_paths(files):
    seen = {}
    out = []
    for f in files:
        if f.path not in seen:
            seen[f.path] = True
            out.append(f)
    return out

def _collect_dart_symbols(app_target):
    info = app_target[AppleSymbolsInfo] if AppleSymbolsInfo in app_target else None
    debug_files = []
    map_files = []
    if info != None:
        # lint-allow: depset-flatten terminal: bounded by the target architectures of one app
        debug_files = dedup_apple_symbols(info.debug_info.to_list())

        # lint-allow: depset-flatten terminal: bounded by the target architectures of one app
        map_files = dedup_apple_symbols(info.obfuscation_map.to_list())
    if not debug_files and not map_files and OutputGroupInfo in app_target:
        og = app_target[OutputGroupInfo]
        if hasattr(og, "debug_info"):
            # lint-allow: depset-flatten terminal: bounded by the target architectures of one app
            debug_files = dedup_apple_symbols(og.debug_info.to_list())
        if hasattr(og, "obfuscation_map"):
            # lint-allow: depset-flatten terminal: bounded by the target architectures of one app
            map_files = dedup_apple_symbols(og.obfuscation_map.to_list())
    return debug_files, map_files

def _flutter_symbols_upload_impl(ctx):
    if ctx.attr.service == "crashlytics" and ctx.file.config == None:
        fail(
            "%s: `config` (for example `ios/Runner/GoogleService-Info.plist`) " % ctx.label +
            "is required when `service = \"crashlytics\"`",
        )

    app_target = ctx.attr.app
    dsym_files = []
    if OutputGroupInfo in app_target and hasattr(app_target[OutputGroupInfo], "dsyms"):
        # lint-allow: depset-flatten terminal: bounded by the dSYM bundles of one app
        dsym_files = _dedup_paths(app_target[OutputGroupInfo].dsyms.to_list())

    debug_files, map_files = _collect_dart_symbols(app_target)

    ws = ctx.workspace_name
    manifest = ctx.actions.declare_file(ctx.label.name + ".symbols_upload.json")
    ctx.actions.write(
        output = manifest,
        content = json.encode({
            "target_label": str(ctx.label),
            "app_label": str(app_target.label),
            "service": ctx.attr.service,
            # lint-allow: flutter-build-mode the text of a message
            "compilation_mode": ctx.var.get("COMPILATION_MODE", ""),
            "refusal": device_debug_refusal(app_target) or ship_refusal(
                ctx.label,
                app_target.label,
                flutter_app_mode(app_target),
                ctx.attr._build_mode[BuildModeInfo],
                only_unasked = True,
            ),
            "tool": runfiles_path(ctx.executable.tool, ws),
            "config": runfiles_path(ctx.file.config, ws) if ctx.file.config else "",
            "dsyms": [runfiles_path(f, ws) for f in dsym_files],
            "debug_info": [runfiles_path(f, ws) for f in debug_files],
            "obfuscation_map": [runfiles_path(f, ws) for f in map_files],
        }) + "\n",
    )

    exe_name = ctx.label.name + (".exe" if ctx.executable._launcher.basename.endswith(".exe") else "")
    executable = ctx.actions.declare_file(exe_name)
    ctx.actions.symlink(
        output = executable,
        target_file = ctx.executable._launcher,
        is_executable = True,
    )

    extra_files = [manifest, ctx.executable.tool] + dsym_files + debug_files + map_files
    if ctx.file.config:
        extra_files.append(ctx.file.config)

    runfiles = ctx.runfiles(files = extra_files)
    runfiles = runfiles.merge(ctx.attr._launcher[DefaultInfo].default_runfiles)
    runfiles = runfiles.merge(ctx.attr.tool[DefaultInfo].default_runfiles)

    return [
        DefaultInfo(executable = executable, runfiles = runfiles),
        RunEnvironmentInfo(
            environment = {"FLUTTER_SYMBOLS_UPLOAD_CONFIG": runfiles_path(manifest, ws)},
        ),
    ]

flutter_symbols_upload = rule(
    implementation = _flutter_symbols_upload_impl,
    executable = True,
    attrs = {
        "app": attr.label(
            mandatory = True,
            aspects = [symbols_aspect, apple_flutter_bundle_aspect],
            doc = (
                "The `flutter_ios_app` or `ios_application` target whose `.dSYM` bundles " +
                "(`dsyms` output group) and Dart symbol files (`debug_info` / " +
                "`obfuscation_map`) are uploaded."
            ),
        ),
        "service": attr.string(
            mandatory = True,
            values = ["crashlytics", "sentry", "custom"],
            doc = (
                "Upload tool preset: `\"crashlytics\"` (`<tool> -gsp <config> -p ios <dsyms>`), " +
                "`\"sentry\"` (`<tool> debug-files upload <paths>`), or `\"custom\"` " +
                "(`<tool> <paths>`)."
            ),
        ),
        "tool": attr.label(
            mandatory = True,
            executable = True,
            cfg = "exec",
            doc = (
                "Executable label for the symbol uploader (for example " +
                "`@firebase_ios_sdk//:upload-symbols` or `@sentry//:sentry-cli`)."
            ),
        ),
        "config": attr.label(
            allow_single_file = True,
            doc = (
                "Service configuration file (such as `ios/Runner/GoogleService-Info.plist`). " +
                "Required when `service = \"crashlytics\"`; optional for `sentry` and `custom`."
            ),
        ),
        "_launcher": attr.label(
            default = Label("//flutter/private/tools:symbols_upload"),
            executable = True,
            cfg = "exec",
            doc = "Host launcher binary resolving runfiles and invoking `tool`.",
        ),
    } | BUILD_MODE_ATTR,
    doc = (
        "Creates a runnable `bazel run` target that collects an iOS app's `.dSYM` bundles " +
        "(`--apple_generate_dsym`) and optional Dart symbol files (`split_debug_info = True` / " +
        "`obfuscate = True`) and invokes a symbol upload tool outside the build.\n\n" +
        "Run with `bazel run -c opt --apple_generate_dsym //:<name>` (or pass `-- --dry-run` " +
        "to print the command and every path without uploading). Authentication tokens are never " +
        "read from `BUILD` files or build actions; they are inherited from the runtime " +
        "environment when `bazel run` executes. A debug app is refused when the command runs."
    ),
)
