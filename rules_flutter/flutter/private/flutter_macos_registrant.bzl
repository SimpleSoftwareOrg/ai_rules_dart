"""macOS native plugin registrant rule.

Generates GeneratedPluginRegistrant.swift from FlutterApplicationInfo plugin metadata.
"""

load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:macos_one_cpu.bzl", "MACOS_ONE_CPU_ATTR")
load("//flutter/private:plugin_registrant.bzl", "generate_native_plugin_registrant")

visibility(["//flutter/..."])

def _flutter_macos_registrant_impl(ctx):
    plugins = ctx.attr.application[FlutterApplicationInfo].plugins
    registrant = generate_native_plugin_registrant(
        ctx,
        plugins,
        "macos",
        exclude_plugins = ctx.attr.exclude_plugins,
    )
    return [
        DefaultInfo(files = depset([registrant])),
        OutputGroupInfo(
            swift = depset([registrant]),
        ),
    ]

flutter_macos_registrant = rule(
    implementation = _flutter_macos_registrant_impl,
    attrs = {
        "application": attr.label(
            doc = "A flutter_application target providing FlutterApplicationInfo with plugin metadata.",
            mandatory = True,
            providers = [FlutterApplicationInfo],
        ),
        "exclude_plugins": attr.string_list(
            doc = "Implementing package names to leave out of the registrant. A name that is not a native macOS plugin of the application is an error, listing the valid names.",
        ),
        "_macos_one_cpu": MACOS_ONE_CPU_ATTR,
    },
    doc = "Generates the Swift native plugin registrant for macOS.",
)
