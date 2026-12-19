"""Collects Dart split debug info and obfuscation maps from an Apple app bundle."""

load("//flutter:providers.bzl", "FlutterApplicationInfo")

visibility(["//flutter/..."])

_AppleSymbolsInfo = provider(
    doc = "Dart symbols and obfuscation maps collected across an Apple app bundle's dependencies.",
    fields = {
        "apps": "depset[struct]: leaf application records (`label`, `is_debug`).",
        "debug_info": "depset[File]: `.symbols` files from `flutter_application` targets.",
        "obfuscation_map": "depset[File]: `.obfuscation_map.json` files from `flutter_application` targets.",
    },
)

AppleSymbolsInfo = _AppleSymbolsInfo

# Edges from `ios_application` / `macos_application` down to `flutter_application`:
# - `deps` carries the split-transitioned runner, app framework, and native frameworks.
# - `additional_contents` carries macOS App.framework / native libs / kernel blob.
# - `frameworks` carries dynamic frameworks (including `apple_model` frameworks).
# - `framework_imports` connects `apple_dynamic_framework_import` to `flutter_ios_framework`.
# - `application` connects Flutter Apple wrapper rules to `flutter_application`.
#
# `version` is deliberately omitted: it does not go through `rules_apple`'s
# `deps` split transition and has its own min-OS transition, so traversing it
# would reach `flutter_application` in the wrong configuration.
_ASPECT_ATTRS = [
    "additional_contents",
    "application",
    "deps",
    "framework_imports",
    "frameworks",
]

def _forwarded_application(ctx):
    """Returns the wrapped `application` target if this rule forwards `FlutterApplicationInfo`, else None."""
    dep = getattr(ctx.rule.attr, "application", None)
    if type(dep) == "list":
        dep = dep[0] if len(dep) == 1 else None
    if type(dep) == "Target" and FlutterApplicationInfo in dep:
        return dep
    return None

def _symbols_aspect_impl(target, ctx):
    if FlutterApplicationInfo in target and _forwarded_application(ctx) == None:
        app_info = target[FlutterApplicationInfo]
        og = target[OutputGroupInfo] if OutputGroupInfo in target else None
        debug_info = getattr(og, "debug_info", None) if og != None else None
        if debug_info == None:
            debug_info = app_info.debug_info
        obfuscation_map = getattr(og, "obfuscation_map", None) if og != None else None
        if obfuscation_map == None:
            obfuscation_map = depset([app_info.obfuscation_map] if app_info.obfuscation_map else [])
        return [_AppleSymbolsInfo(
            apps = depset([struct(
                label = ctx.label,
                is_debug = app_info.mode == "debug",
            )]),
            debug_info = debug_info,
            obfuscation_map = obfuscation_map,
        )]

    apps = []
    debug_info = []
    obfuscation_map = []
    for attr_name in _ASPECT_ATTRS:
        val = getattr(ctx.rule.attr, attr_name, None)
        if val == None:
            continue
        deps = val.keys() if type(val) == "dict" else (val if type(val) == "list" else [val])
        for dep in deps:
            if type(dep) == "Target" and _AppleSymbolsInfo in dep:
                info = dep[_AppleSymbolsInfo]
                apps.append(info.apps)
                debug_info.append(info.debug_info)
                obfuscation_map.append(info.obfuscation_map)
    return [_AppleSymbolsInfo(
        apps = depset(transitive = apps),
        debug_info = depset(transitive = debug_info),
        obfuscation_map = depset(transitive = obfuscation_map),
    )]

symbols_aspect = aspect(
    implementation = _symbols_aspect_impl,
    attr_aspects = _ASPECT_ATTRS,
    doc = (
        "Walks an Apple app bundle's dependencies across `rules_apple`'s split " +
        "transitions and collects `debug_info` and `obfuscation_map` from every " +
        "`flutter_application` in the exact configuration(s) shipped in the bundle."
    ),
)

def _format_label(ctx, label):
    if label.workspace_name == ctx.label.workspace_name and label.package == ctx.label.package:
        return ":" + label.name
    return str(label)

def _missing_symbols_message(ctx, apps):
    if not apps:
        return "%s: no flutter_application found under %s." % (ctx.label, _format_label(ctx, ctx.attr.app.label))
    app_labels = sorted({_format_label(ctx, a.label): True for a in apps}.keys())
    targets_text = ", ".join(app_labels)
    if any([a.is_debug for a in apps]):
        return (
            "%s: debug builds have no Dart symbols (-c dbg runs the JIT kernel, not AOT " +
            "compilation). Build in release or profile mode (-c opt) and set " +
            "split_debug_info = True on %s."
        ) % (ctx.label, targets_text)
    return (
        "%s: no Dart symbols were emitted because split_debug_info is off; " +
        "set split_debug_info = True on %s."
    ) % (ctx.label, targets_text)

def _dedup_by_basename(files):
    """Deduplicates files by basename so one architecture's outputs appear once."""
    seen = {}
    unique = []
    for f in files:
        if f.basename not in seen:
            seen[f.basename] = True
            unique.append(f)
    return unique

dedup_apple_symbols = _dedup_by_basename

def _flutter_apple_symbols_impl(ctx):
    info = ctx.attr.app[_AppleSymbolsInfo]

    # lint-allow: depset-flatten terminal: bounded by the target architectures of one app
    debug_files = _dedup_by_basename(info.debug_info.to_list())
    if debug_files:
        # lint-allow: depset-flatten terminal: bounded by the target architectures of one app
        map_files = _dedup_by_basename(info.obfuscation_map.to_list())
        debug_set = depset(debug_files)
        map_set = depset(map_files)
        return [
            DefaultInfo(files = depset(transitive = [debug_set, map_set])),
            OutputGroupInfo(
                debug_info = debug_set,
                obfuscation_map = map_set,
            ),
        ]

    # lint-allow: depset-flatten terminal: bounded by the leaf flutter_application targets of one app
    apps = info.apps.to_list()
    message = _missing_symbols_message(ctx, apps)
    missing = ctx.actions.declare_file("%s.missing_symbols" % ctx.label.name)
    ctx.actions.run(
        executable = ctx.executable._tool,
        arguments = ["fail", message],
        outputs = [missing],
        mnemonic = "FlutterAppleSymbolsMissing",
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

flutter_apple_symbols = rule(
    implementation = _flutter_apple_symbols_impl,
    attrs = {
        "app": attr.label(
            doc = "The `ios_application` or `macos_application` target to collect symbols from.",
            mandatory = True,
            aspects = [symbols_aspect],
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
        "(`.obfuscation_map.json`) from the `flutter_application` built inside an " +
        "`ios_application` or `macos_application`."
    ),
)

def declare_apple_app_symbols(name, tags, visibility, testonly = False):
    """Declares `<name>_symbols` for a `flutter_ios_app` or `flutter_macos_app`.

    Always tagged `manual` so `bazel build //...` succeeds when `split_debug_info`
    is off or in debug builds; building `<name>_symbols` explicitly fails in an
    action when no `.symbols` files were emitted.

    Args:
        name: The app target name (`:<name>` is passed as `app`).
        tags: App target tags (`"manual"` is ensured on `<name>_symbols`).
        visibility: Visibility of `<name>_symbols` (matches the app target).
        testonly: Whether the app target is `testonly`.
    """
    symbol_tags = tags if "manual" in tags else tags + ["manual"]
    flutter_apple_symbols(
        name = name + "_symbols",
        app = ":" + name,
        tags = symbol_tags,
        visibility = visibility,
        testonly = testonly,
    )
