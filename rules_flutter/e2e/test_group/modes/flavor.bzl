"""A Flutter library that a rule of the user builds with another flavor setting."""

load("@rules_dart//dart:providers.bzl", "DartInfo")

def _flavor_impl(_settings, attr):
    return {"//modes:flavor": attr.flavor}

_flavor = transition(
    implementation = _flavor_impl,
    inputs = [],
    outputs = ["//modes:flavor"],
)

def _flavor_library_impl(ctx):
    return [ctx.attr.library[DartInfo], ctx.attr.library[DefaultInfo]]

flavor_library = rule(
    implementation = _flavor_library_impl,
    attrs = {
        "flavor": attr.string(mandatory = True),
        "library": attr.label(mandatory = True, providers = [DartInfo]),
    },
    cfg = _flavor,
)
