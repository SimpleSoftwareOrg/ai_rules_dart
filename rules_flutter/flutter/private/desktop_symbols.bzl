"""Exposes Dart split debug info and obfuscation maps for Linux and Windows desktop apps."""

load("//flutter:providers.bzl", "FlutterApplicationInfo", "FlutterBundleInfo")

visibility(["//flutter/..."])

def desktop_app_symbols_outputs(application):
    """Returns `(debug_info, obfuscation_map)` depsets from a `flutter_application`.

    Args:
        application: A `flutter_application` Target providing `FlutterApplicationInfo`
            and optionally `OutputGroupInfo`.

    Returns:
        A tuple of `(debug_info, obfuscation_map)` depsets of Files.
    """
    app_info = application[FlutterApplicationInfo]
    og = application[OutputGroupInfo] if OutputGroupInfo in application else None
    debug_info = getattr(og, "debug_info", None) if og != None else None
    if debug_info == None:
        debug_info = getattr(app_info, "debug_info", None) or depset()
    obfuscation_map = getattr(og, "obfuscation_map", None) if og != None else None
    if obfuscation_map == None:
        obf = getattr(app_info, "obfuscation_map", None)
        obfuscation_map = depset([obf] if obf else [])
    return debug_info, obfuscation_map

def _format_label(ctx, label):
    if label.workspace_name == ctx.label.workspace_name and label.package == ctx.label.package:
        return ":" + label.name
    return str(label)

def _dedup_by_basename(files):
    seen = {}
    unique = []
    for f in files:
        if f.basename not in seen:
            seen[f.basename] = True
            unique.append(f)
    return unique

def _missing_symbols_message(ctx, is_debug):
    target = ctx.attr.application if ctx.attr.application != None else ctx.attr.app
    target_text = _format_label(ctx, target.label)
    if is_debug:
        return (
            "%s: debug builds have no Dart symbols (-c dbg runs the JIT kernel, not AOT " +
            "compilation). Build in release or profile mode (-c opt) and set " +
            "split_debug_info = True on %s."
        ) % (ctx.label, target_text)
    return (
        "%s: no Dart symbols were emitted because split_debug_info is off; " +
        "set split_debug_info = True on %s."
    ) % (ctx.label, target_text)

def _flutter_desktop_symbols_impl(ctx):
    og = ctx.attr.app[OutputGroupInfo] if OutputGroupInfo in ctx.attr.app else None
    debug_info = getattr(og, "debug_info", None) if og != None else None
    obfuscation_map = getattr(og, "obfuscation_map", None) if og != None else None

    # lint-allow: depset-flatten terminal: bounded by the single target architecture of one desktop app
    debug_files = _dedup_by_basename(debug_info.to_list()) if debug_info != None else []
    if debug_files:
        # lint-allow: depset-flatten terminal: bounded by the single target architecture of one desktop app
        map_files = _dedup_by_basename(obfuscation_map.to_list()) if obfuscation_map != None else []
        debug_set = depset(debug_files)
        map_set = depset(map_files)
        return [
            DefaultInfo(files = depset(transitive = [debug_set, map_set])),
            OutputGroupInfo(
                debug_info = debug_set,
                obfuscation_map = map_set,
            ),
        ]

    is_debug = False
    if FlutterBundleInfo in ctx.attr.app:
        is_debug = ctx.attr.app[FlutterBundleInfo].mode == "debug"
    elif ctx.attr.application != None:
        is_debug = ctx.attr.application[FlutterApplicationInfo].mode == "debug"

    message = _missing_symbols_message(ctx, is_debug)
    missing = ctx.actions.declare_file("%s.missing_symbols" % ctx.label.name)
    ctx.actions.run(
        executable = ctx.executable._tool,
        arguments = ["fail", message],
        outputs = [missing],
        mnemonic = "FlutterDesktopSymbolsMissing",
        progress_message = "Checking Dart symbols for %{label}",
        toolchain = None,
    )
    return [
        DefaultInfo(files = depset([missing])),
        OutputGroupInfo(
            debug_info = depset([missing]),
            obfuscation_map = depset([missing]),
        ),
    ]

flutter_desktop_symbols = rule(
    implementation = _flutter_desktop_symbols_impl,
    attrs = {
        "app": attr.label(
            doc = "The Linux or Windows app target whose forwarded `debug_info` and `obfuscation_map` output groups are collected.",
            mandatory = True,
        ),
        "application": attr.label(
            doc = "The `flutter_application` target built into `app`, named in missing-symbols errors.",
            providers = [FlutterApplicationInfo],
        ),
        "_tool": attr.label(
            default = Label("//flutter/private/tools:apple_symbols"),
            executable = True,
            cfg = "exec",
            doc = "Host tool invoked when symbols are absent so the failure happens in an action.",
        ),
    },
    doc = (
        "`<name>_symbols`: Dart split debug info (`.symbols`) and obfuscation map " +
        "(`.obfuscation_map.json`) from a `flutter_linux_app` or `flutter_windows_app`."
    ),
)

def declare_desktop_app_symbols(name, application, tags, visibility, target_compatible_with = None, testonly = False):
    """Declares `<name>_symbols` for a `flutter_linux_app` or `flutter_windows_app`.

    Always tagged `manual` so `bazel build //...` succeeds when `split_debug_info`
    is off or in debug builds; building `<name>_symbols` explicitly fails in an
    action when no `.symbols` file was emitted.

    Args:
        name: The app target name (`:<name>` is passed as `app`).
        application: The `flutter_application` target label passed to the app.
        tags: App target tags (`"manual"` is ensured on `<name>_symbols`).
        visibility: Visibility of `<name>_symbols` (matches the app target).
        target_compatible_with: Optional platform compatibility constraints matching the app target.
        testonly: Whether the app target is `testonly`.
    """
    symbol_tags = tags if "manual" in tags else tags + ["manual"]
    extra = {}
    if target_compatible_with:
        extra["target_compatible_with"] = target_compatible_with
    flutter_desktop_symbols(
        name = name + "_symbols",
        app = ":" + name,
        application = application,
        tags = symbol_tags,
        visibility = visibility,
        testonly = testonly,
        **extra
    )
