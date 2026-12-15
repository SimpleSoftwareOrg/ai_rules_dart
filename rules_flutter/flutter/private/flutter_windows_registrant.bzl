"""Windows native plugin registrant rule.

Generates generated_plugin_registrant.cc and .h from FlutterApplicationInfo plugin metadata.
"""

load("//flutter:providers.bzl", "FlutterApplicationInfo")
load(
    "//flutter/private:plugin_registrant.bzl",
    "DESKTOP_REGISTRANT_CHECK_TOOL_ATTR",
    "generate_native_plugin_registrant",
    "generate_native_plugin_registrant_header",
    "register_desktop_registrant_check",
)

visibility(["//flutter/..."])

def _flutter_windows_registrant_impl(ctx):
    plugins = ctx.attr.application[FlutterApplicationInfo].plugins
    registrant = generate_native_plugin_registrant(ctx, plugins, "windows")
    header = generate_native_plugin_registrant_header(ctx, "windows")
    files = [registrant]
    if header:
        files.append(header)
    return [DefaultInfo(files = depset(files))]

flutter_windows_registrant = rule(
    implementation = _flutter_windows_registrant_impl,
    attrs = {
        "application": attr.label(
            doc = "A flutter_application target providing FlutterApplicationInfo with plugin metadata.",
            mandatory = True,
            providers = [FlutterApplicationInfo],
        ),
    },
    doc = "Generates the C++ native plugin registrant (.cc and .h) for Windows.",
)

def _flutter_windows_registrant_check_impl(ctx):
    plugins = ctx.attr.application[FlutterApplicationInfo].plugins
    return register_desktop_registrant_check(ctx, plugins, "windows", ctx.files.srcs)

flutter_windows_registrant_check = rule(
    implementation = _flutter_windows_registrant_check_impl,
    attrs = {
        "application": attr.label(
            doc = "A flutter_application target providing FlutterApplicationInfo with plugin metadata.",
            mandatory = True,
            providers = [FlutterApplicationInfo],
        ),
        "srcs": attr.label_list(
            doc = "Committed generated_plugin_registrant.cc and .h files to validate against the graph.",
            allow_files = [".cc", ".h"],
            mandatory = True,
        ),
        "_registrant_check": DESKTOP_REGISTRANT_CHECK_TOOL_ATTR,
    },
    doc = "Validates committed Windows generated_plugin_registrant files against the application's plugin graph.",
)
