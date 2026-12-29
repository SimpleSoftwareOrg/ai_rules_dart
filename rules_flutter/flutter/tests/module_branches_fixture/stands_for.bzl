"""A rule that hands on the library it names in `library`, as a merged pub cycle's member does."""

load("@rules_dart//dart:providers.bzl", "DartInfo")

def _stands_for_impl(ctx):
    library = ctx.attr.library
    return [library[DartInfo], DefaultInfo(files = library[DefaultInfo].files)]

stands_for = rule(
    implementation = _stands_for_impl,
    attrs = {"library": attr.label(mandatory = True, providers = [DartInfo], doc = "The library that is handed on.")},
)
