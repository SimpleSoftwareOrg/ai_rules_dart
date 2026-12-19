"""Windows native plugin registrant rule.

Generates generated_plugin_registrant.cc and .h from FlutterApplicationInfo plugin metadata.
"""

load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:plugin_registrant.bzl", "generate_native_plugin_registrant", "generate_native_plugin_registrant_header")

visibility(["//flutter/..."])

def _flutter_windows_registrant_impl(ctx):
    plugins = ctx.attr.application[FlutterApplicationInfo].plugins
    registrant = generate_native_plugin_registrant(
        ctx,
        plugins,
        "windows",
        exclude_plugins = ctx.attr.exclude_plugins,
    )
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
        "exclude_plugins": attr.string_list(
            doc = "Implementing package names to leave out of the registrant. A name that is not a native Windows plugin of the application is an error, listing the valid names.",
        ),
    },
    doc = "Generates the C++ native plugin registrant (.cc and .h) for Windows.",
)
