"""A rule that hands on the library it names in `library`, as a merged pub cycle's member does, and a generator."""

load("@rules_dart//dart:providers.bzl", "DartInfo")

def _stands_for_impl(ctx):
    library = ctx.attr.library
    return [library[DartInfo], DefaultInfo(files = library[DefaultInfo].files)]

stands_for = rule(
    implementation = _stands_for_impl,
    attrs = {
        "deps": attr.label_list(doc = "What it reads and does not hand on."),
        "library": attr.label(mandatory = True, providers = [DartInfo], doc = "The library that is handed on."),
        "target": attr.string(doc = "What it is told, as a rule is that generates a library."),
    },
)

def _written_from_impl(ctx):
    ctx.actions.write(ctx.outputs.out, "const written = true;\n")
    return [DefaultInfo(files = depset([ctx.outputs.out]))]

written_from = rule(
    implementation = _written_from_impl,
    attrs = {
        "deps": attr.label_list(providers = [DartInfo], doc = "The libraries it reads."),
        "out": attr.output(mandatory = True, doc = "The Dart file it writes."),
    },
)
