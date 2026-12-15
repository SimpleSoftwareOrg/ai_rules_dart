"""Helpers for flutter_apple_plugin_library: the Swift generated header's include path."""

load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

visibility(["//flutter/..."])

def _swift_generated_header_include_impl(ctx):
    """Publish the generated header's directory as a quote include path."""
    headers = [
        header
        for header in ctx.attr.swift[CcInfo].compilation_context.direct_public_headers
        if header.basename == ctx.attr.header_name
    ]
    if len(headers) != 1:
        fail(
            "flutter_apple_plugin_library: expected exactly one generated header %s on %s, got %s" % (
                ctx.attr.header_name,
                ctx.attr.swift.label,
                [header.path for header in headers],
            ),
        )
    return [CcInfo(
        compilation_context = cc_common.create_compilation_context(
            quote_includes = depset([headers[0].dirname]),
        ),
    )]

_swift_generated_header_include = rule(
    implementation = _swift_generated_header_include_impl,
    attrs = {
        "header_name": attr.string(
            mandatory = True,
            doc = "Basename of the Swift module's generated Objective-C header.",
        ),
        "swift": attr.label(
            mandatory = True,
            providers = [CcInfo],
            doc = "The `swift_library` whose generated header the ObjC sources import.",
        ),
    },
    doc = "Adds the directory of a Swift module's generated header to the quote " +
          "include path, so ObjC sources import it by its plain basename.",
)

def emit_plugin_swift_header_include_target(spec, swift_target, name = None):
    """Emit the target that makes `<module_name>-Swift.h` findable by basename.

    Args:
        spec: Plugin spec struct.
        swift_target: Target label string for the Swift library.
        name: Optional target name override.

    Returns:
        The emitted target label string.
    """
    target = name or ("_%s__swift_include" % spec.name)
    _swift_generated_header_include(
        name = target,
        header_name = "%s-Swift.h" % spec.module_name,
        swift = swift_target,
        tags = spec.internal_tags,
        target_compatible_with = spec.target_compatible_with,
        visibility = ["//visibility:private"],
    )
    return ":" + target
